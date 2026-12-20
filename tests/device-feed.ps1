$ErrorActionPreference = 'Stop'
$tokens = $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0] }
foreach ($name in @('Invoke-MainFlow','Complete-MainFlow','Show-DeviceQueryFailure','Start-UiTask','Read-DeviceFeed','Get-LaunchSnapshot','Test-LaunchTarget','Get-SessionView','Test-ProcessExited')) {
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $true)
    . ([scriptblock]::Create($fn.Extent.Text))
}

function Frame([string]$Text) { '{0:x4}{1}' -f [Text.Encoding]::UTF8.GetByteCount($Text), $Text }
$shared = @{}
$owner = [pscustomobject]@{ Frames=[Collections.ArrayList]::new() }
$owner | Add-Member ScriptMethod BeginInvoke { param($Notify) & $Notify }
function Replay([string]$Text) {
    $owner.Frames.Clear()
    $stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Text))
    try { Read-DeviceFeed $stream $shared $owner { [void]$owner.Frames.Add($shared.Snapshot) } }
    finally { $stream.Dispose() }
    if ($shared.Snapshot) { throw 'EOF left a usable snapshot' }
}
$one = Frame "host:5555  device model:手机 transport_id:7`nusb unauthorized transport_id:8`n"
$two = Frame "host:5555 device transport_id:9`nusb device transport_id:10`n"
Replay (($one.Replace("`n","`r`n")) + '0000' + $two + (Frame "usb offline transport_id:10`n"))
$f = $owner.Frames
if ($f.Count -ne 4 -or $f[0].Devices.Count -ne 1 -or $f[0].Transports['host:5555'] -ne '7' -or
    $f[1].Devices.Count -or $f[2].Devices.Count -ne 2 -or $f[2].Transports['host:5555'] -ne '9' -or
    $f[3].Devices.Count -or $f[3].Generation -ne 4) { throw 'Wrong transport or state after reconnect' }
foreach ($bad in @('zzzz','0004x',(Frame "usb device`n"),(Frame "usb device transport_id:1`nusb device transport_id:2`n"))) {
    Replay ($one + $bad)
    if ($owner.Frames.Count -ne 1) { throw 'Malformed list published' }
}
'PASS device feed regression'
# 同一地址换手机、监听结束或切换工具后，旧选择不能用于启动。
Replay ($one + $two)
$old = $owner.Frames[0]
$adb = 'fixture'
$script:deviceFeed = @{
    Path=$adb; Process=@{ HasExited=$false }; Async=@{ IsCompleted=$false }
    Shared=@{ Snapshot=$old }; Confirmed=$old; Verified=[Diagnostics.Stopwatch]::StartNew()
}
$script:mainFlow = @{}
$script:showTempHint = { param($Text) $script:hint=$Text }
if (!(Get-LaunchSnapshot) -or !(Test-LaunchTarget $old 'host:5555')) { throw 'Valid selection rejected' }
$deviceFeed.Shared.Snapshot = $owner.Frames[1]
if ((Get-LaunchSnapshot) -or (Test-LaunchTarget $old 'host:5555') -or !$mainFlow.RefreshPending -or !$hint) {
    throw 'Reassigned address accepted'
}
$deviceFeed.Shared.Snapshot = $old
$deviceFeed.Async.IsCompleted = $true
if (Get-LaunchSnapshot) { throw 'Dead worker accepted' }
$deviceFeed.Async.IsCompleted = $false
$deviceFeed.Process.HasExited = $true
if ((Get-LaunchSnapshot) -or (Test-LaunchTarget $old 'host:5555')) { throw 'Dead client accepted' }
$deviceFeed.Process.HasExited = $false
$deviceFeed.Path = 'other'
if (Get-LaunchSnapshot) { throw 'Previous tool accepted' }

# UI 和退出确认共用同一份进程分类，已关窗的投屏仍可停止，但不算后台录屏。
$scrcpyProcs = @(
    @{ Serial='closed'; Proc=@{ HasExited=$false }; MirrorWindow=@{ Closed=$true } },
    @{ Serial='record'; Proc=@{ HasExited=$false }; Rec=$true; RecBg=$true },
    @{ Serial='preview'; Proc=@{ HasExited=$false }; Rec=$true },
    @{ Serial='gone'; Proc=@{ HasExited=$true }; Rec=$true; RecBg=$true }
)
$view = Get-SessionView
if ($view.Live.Count -ne 3 -or $view.Active.Count -ne 2 -or $view.Recordings.Count -ne 2 -or
    ($view.Background -join ',') -ne 'record' -or ($view.Mirroring -join ',') -ne 'preview') { throw 'Wrong session state' }
'PASS launch and session regression'

# 复用真实主流程。隔离 UI 外观，只观察是否启动、是否排队和忙态是否释放。
Add-Type -AssemblyName System.Windows.Forms
$deviceFeed.Path = $adb
$form = @{ IsDisposed=$false }
$flag = @{ Busy=$false }
$script:deviceScanState = @{ Pending=[Collections.ArrayList]::new(); Active=@{ Kind='status' } }
$fixture = @{ Starts=0; Scans=0 }
function Ensure-Devices {
    param($Owner,$OnDone,$OnFinally)
    $fixture.Scans++
    $fixture.OnDone = $OnDone
    $fixture.OnFinally = $OnFinally
}
$launch = {
    param($Devices,$Snapshot)
    if ($Devices.Count -ne 1 -or $Devices[0] -ne 'host:5555') { throw 'Wrong selected device' }
    $fixture.Starts++
    $fixture.Snapshot = $Snapshot
}
Invoke-MainFlow $launch -Source "cast" -Flag $flag -WithDevices -Launch
if ($flag.Busy -or $fixture.Scans -or !$fixture.Snapshot) { throw 'Hot launch queued or left busy' }
$deviceFeed.Process.HasExited = $true
Invoke-MainFlow $launch -Source "cast" -Flag $flag -WithDevices -Launch
if (!$flag.Busy -or $fixture.Scans -ne 1 -or $fixture.Starts -ne 1) { throw 'Fallback did not wait for the asynchronous scan' }
try { & $fixture.OnDone @{ Success=$true; Devices=@('host:5555') } } finally { & $fixture.OnFinally }
if ($flag.Busy -or $fixture.Snapshot -or $fixture.Starts -ne 2) { throw 'Missing fallback or busy state was not cleared' }

Invoke-MainFlow $launch -Source "cast" -Flag $flag -WithDevices -Launch
$deviceFeed.Process.HasExited = $false
try { & $fixture.OnDone @{ Success=$true; Devices=@('host:5555') } } finally { & $fixture.OnFinally }
if ($flag.Busy -or !$fixture.Snapshot -or $fixture.Starts -ne 3) { throw 'Fallback ignored the newly verified snapshot' }

$deviceFeed.Process.HasExited = $true
Invoke-MainFlow $launch -Source "cast" -Flag $flag -WithDevices -Launch
try { & $fixture.OnDone @{ Success=$false; Devices=@() } } finally { & $fixture.OnFinally }
if ($flag.Busy -or !$script:hintKeepAfterFlow -or $fixture.Starts -ne 3) { throw 'Failed query did not show its error or left the action busy' }

Invoke-MainFlow $launch -Source "cast" -Flag $flag -WithDevices -Launch
& $fixture.OnFinally
if ($flag.Busy -or $fixture.Starts -ne 3 -or $form.Cursor -ne [Windows.Forms.Cursors]::Default) { throw 'Cancelled scan did not release the cursor and busy state' }
$deviceFeed.Process.HasExited = $false
$deviceFeed.Verified = @{ Elapsed=[TimeSpan]::FromMinutes(2) }
if (Get-LaunchSnapshot) { throw 'Expired snapshot accepted' }
function Start-NextDeviceScan {}
foreach ($kind in 'status','status','ensure','stop','shutdown') { Start-UiTask -Kind $kind }
if (($deviceScanState.Pending.Kind -join ',') -ne 'shutdown,stop,ensure,status') { throw 'Wrong priority' }
'PASS hot launch, fallback and queue priority'
