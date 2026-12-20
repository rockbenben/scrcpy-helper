$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join "`n") }

$definitions = @(
    'Invoke-UsbWirelessConnection','Invoke-ConnectDevices','Invoke-DeviceScan','Wait-DeviceScan','Get-AdbDeviceState',
    'Test-CommandSuccess','Get-CommandDetail','Test-TcpAddress','Test-MdnsSerial','Test-Wireless',
    'Start-WirelessMirror','New-ScreenLaunch','Start-Scrcpy','Split-WindowsArguments','Fm-WinArg','Get-MirrorArgs','Get-VideoArgs',
    'Get-DeviceConnectionGroups','Get-DeviceMirrorTargets',
    'Get-DisplayCompatibilityArgs','Get-HwDecArgs','Get-AudioArgs',
    'Get-ControlArgs','Get-WindowArgs','Get-FriendlyName','Touch-KnownDevice','Test-AutoConnectExcluded',
    'Get-SessionView','Stop-DevicesUi','Invoke-StopItems','Test-ProcessExited','Wait-ScrcpyExit',
    'Update-ProcessLifecycle','Release-ExitedProcess'
)
foreach ($definition in $definitions) {
    $node = $ast.Find({ param($n)
        $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $definition
    }, $true)
    . ([scriptblock]::Create($node.Extent.Text))
}
function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ($Actual -cne $Expected) { throw "$Message (expected [$Expected], received [$Actual])" }
}
function Get-ManagerAction([string]$Name) {
    $manager = $ast.Find({ param($n)
        $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-DeviceManager'
    }, $true)
    $assignment = $manager.Find({ param($n)
        $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq ('$' + $Name)
    }, $true)
    return $assignment.Right.Expression.ScriptBlock.GetScriptBlock()
}

$adb = 'fixture-adb'
$exe = 'fixture-scrcpy'
$usbSerial = 'selected-usb'
$otherAddress = '192.0.2.23:5555'
$fixture = @{}
$script:autoConnectExclude = @()
$script:deviceNames = [ordered]@{ 'selected-usb' = 'Selected phone' }
$script:devInfo = @{}
$dlg = @{}
$cGreen = [Drawing.Color]::Green
$cRed = [Drawing.Color]::Red
$cMuted = [Drawing.Color]::Gray
$grpConn = New-Object System.Windows.Forms.ListViewGroup
$grpKnown = New-Object System.Windows.Forms.ListViewGroup
$capNoDev = @{}
$lv = [pscustomobject]@{ Items = [Collections.ArrayList]::new(); SelectedItems = @() }
$lv | Add-Member ScriptMethod BeginUpdate {}
$lv | Add-Member ScriptMethod EndUpdate {}
$updateButtons = Get-ManagerAction 'updateButtons'
$refresh = Get-ManagerAction 'refresh'
$renderDevices = Get-ManagerAction 'renderDevices'
$stopSelected = Get-ManagerAction 'stopSelected'
$btnConnect = @{}; $btnCast = @{}; $btnStop = @{}; $btnAll = @{}
$btnDefault = @{}; $btnDisc = @{}; $btnRename = @{}; $btnForget = @{}; $btnAuto = @{}
$state = @{}

function Save-Settings {}
function Get-DevInfo { param($Serial, [switch]$CachedOnly) return $script:devInfo[$Serial] }
function Show-ResultDialog { param($Owner, $Title, $Heading) $fixture.Dialog = $Heading; return 'ok' }
function Wait-UiTask {
    param($Owner, [scriptblock]$Work, [hashtable]$Inputs, [string[]]$Functions, [string]$Kind)
    $Control = @{ Cancelled = $false }
    $InfoCache = $script:devInfo
    $value = & $Work
    if ($Control.Cancelled) { return [pscustomobject]@{ Cancelled = $true } }
    return $value
}
function Invoke-ShortCommand {
    param($FilePath, [string[]]$ArgumentList, [int]$TimeoutMs, $Control)
    Assert-Equal $FilePath $adb 'Wrong ADB executable'
    $command = $ArgumentList -join ' '
    [void]$fixture.Commands.Add($command)
    $result = [pscustomobject]@{ Started=$true; ExitCode=0; TimedOut=$false; Cancelled=$false; Error=''; Stdout=''; Stderr='' }
    switch ($command) {
        "-s $usbSerial shell ip route" {
            $result.Stdout = '198.51.100.0/24 dev rmnet0 proto kernel scope link src 198.51.100.5'
            if ($fixture.Case -ne 'no-wifi') { $result.Stdout += "`r`n192.0.2.0/24 dev wlan0 proto kernel scope link src 192.0.2.10" }
        }
        "-s $usbSerial shell getprop service.adb.tcp.port" {
            if ($fixture.Case -eq 'cancel' -and $fixture.Restarted) {
                $Control.Cancelled = $true
                $result.Cancelled = $true
            }
            if ($fixture.Restarted) {
                $fixture.PortChecks++
                if ($fixture.PortChecks -eq 2) { $fixture.Port = 5555 }
            }
            $result.Stdout = "$($fixture.Port)"
        }
        "-s $usbSerial tcpip 5555" {
            $fixture.Restarted = $true
        }
        "-s $usbSerial shell getprop ro.serialno" { $result.Stdout = 'USB-PHONE-1' }
        "-s $($fixture.Address) shell getprop ro.serialno" { $result.Stdout = 'USB-PHONE-1' }
        "-s $otherAddress shell getprop ro.serialno" { $result.Stdout = 'USB-PHONE-2' }
        "connect $($fixture.Address)" {
            Assert-Equal $fixture.Port $fixture.ExpectedPort 'Connected before adbd enabled the requested port'
            $fixture.Connected = $true
            $result.Stdout = "connected to $($fixture.Address)"
        }
        'devices' {
            $result.Stdout = "List of devices attached`r`n$otherAddress`tdevice`r`n"
            if (-not $fixture.Unplugged) { $result.Stdout += "$usbSerial`tdevice`r`n" }
            if ($fixture.Connected) {
                $deviceState = if ($fixture.Case -eq 'unauthorized') { 'unauthorized' } else { 'device' }
                $result.Stdout += "$($fixture.Address)`t$deviceState`r`n"
            }
        }
        "disconnect $($fixture.Address)" { $fixture.Connected = $false }
        default { throw "Unexpected ADB command: $command" }
    }
    return $result
}
function Start-Process {
    param($FilePath, $ArgumentList, $WorkingDirectory, [switch]$PassThru, $WindowStyle)
    Assert-Equal $FilePath $exe 'Wrong scrcpy executable'
    Assert-Equal $fixture.Connected $true 'scrcpy started before ADB confirmed the connection'
    [void]$fixture.Launches.Add($ArgumentList)
    $process = [pscustomobject]@{ HasExited=$false; ExitCode=0; Closed=0; Disposed=$false }
    $process | Add-Member ScriptMethod CloseMainWindow { $this.Closed++; $this.HasExited=$true; return $true }
    $process | Add-Member ScriptMethod Dispose { $this.Disposed=$true }
    return $process
}

foreach ($case in @('enable-tcpip', 'existing-port', 'no-wifi', 'cancel', 'unauthorized')) {
    $fixture.Clear()
    $fixture.Case = $case
    $fixture.Port = if ($case -eq 'existing-port') { 37123 } else { -1 }
    $fixture.ExpectedPort = if ($case -eq 'existing-port') { 37123 } else { 5555 }
    $fixture.Address = "192.0.2.10:$($fixture.ExpectedPort)"
    $fixture.Connected = $false
    $fixture.Commands = [Collections.ArrayList]::new()
    $fixture.Launches = [Collections.ArrayList]::new()
    $settings = @{ showConsole=$true; stayAwake=$true; lastWirelessAddr='' }
    $script:knownDevices = [ordered]@{}
    $script:camSessions = @()
    $scrcpyProcs = [Collections.ArrayList]::new()
    $script:devInfo = @{
        $otherAddress = @{ Ver=13; Text='Android 13 · Other phone' }
        $fixture.Address = @{ Ver=13; Text='Android 13 · Selected phone' }
    }

    Start-WirelessMirror $dlg $usbSerial
    if ($case -in @('no-wifi','cancel','unauthorized')) {
        Assert-Equal $fixture.Launches.Count 0 'Started scrcpy without a usable wireless connection'
        Assert-Equal $script:knownDevices.Count 0 'Remembered an unverified wireless address'
        $expectedDialog = if ($case -eq 'cancel') { $null } else { '无线连接失败' }
        Assert-Equal $fixture.Dialog $expectedDialog 'Unexpected feedback on an unsuccessful switch'
        if ($case -in @('no-wifi','cancel')) {
            Assert-Equal ($fixture.Commands -contains "connect $($fixture.Address)") $false 'Connected without a resolved and ready endpoint'
        }
        continue
    }

    Assert-Equal ([bool]$fixture.Restarted) ($case -eq 'enable-tcpip') 'Restarted adbd on the wrong branch'
    Assert-Equal $scrcpyProcs.Count 1 'Expected a single mirroring process'
    Assert-Equal $scrcpyProcs[0].Serial $fixture.Address 'Process was not registered under its wireless address'
    Assert-Equal $settings.lastWirelessAddr $fixture.Address 'Wrong address was remembered for reconnection'
    Assert-Equal ((($fixture.Launches[0] -split ' ')[0..1]) -join ' ') "-s $($fixture.Address)" 'scrcpy was not started with the wireless serial'
    Assert-Equal ($fixture.Launches[0] -match '--keep-active' -and $fixture.Launches[0] -notmatch '--tcpip') $true 'Wrong wireless mirroring arguments'
    $targetProcess = $scrcpyProcs[0].Proc
    Start-WirelessMirror $dlg $otherAddress
    $otherProcess = $scrcpyProcs[1].Proc

    $fixture.Unplugged = $true
    $lv.SelectedItems = @()
    & $refresh
    Assert-Equal (@($state.Groups | ForEach-Object { $_.Connections }) -contains $usbSerial) $false 'Fixture still sees the unplugged USB device'
    $row = $lv.Items | Where-Object { $_.Tag.Serial -ceq $fixture.Address }
    Assert-Equal $row.SubItems[2].Text '无线 · Android 13  ▶ 投屏中' 'Wireless row did not show active mirroring after unplug'
    $lv.SelectedItems = @($row)
    & $updateButtons
    Assert-Equal $btnStop.Enabled $true 'Stop was disabled on the wireless row'
    Assert-Equal $btnCast.Enabled $false 'Wireless row permitted duplicate mirroring'

    $before = $fixture.Commands.Count
    & $renderDevices -OnlyIfChanged
    Assert-Equal ([object]::ReferenceEquals($row,($lv.Items | Where-Object { $_.Tag.Serial -ceq $fixture.Address }))) $true 'Unchanged session rebuilt the list'
    $scrcpyProcs[0].MirrorWindow.Closed = $true
    & $renderDevices -OnlyIfChanged
    Assert-Equal $fixture.Commands.Count $before 'Session refresh queried ADB'
    Assert-Equal $btnCast.Enabled $true 'Window closure did not enable recasting'
    $row = $lv.Items | Where-Object { $_.Tag.Serial -ceq $fixture.Address }
    Assert-Equal $row.SubItems[2].Text '无线 · Android 13' 'Lingering mirror was labelled as a background recording'
    $lv.SelectedItems = @($row)
    & $stopSelected
    Assert-Equal $targetProcess.Closed 1 'Stop did not close the migrated mirroring window'
    Assert-Equal $targetProcess.Disposed $true 'Stopped process was not released'
    Assert-Equal $otherProcess.Closed 0 'Stop closed a different wireless session'
    $row = $lv.Items | Where-Object { $_.Tag.Serial -ceq $fixture.Address }
    Assert-Equal $row.SubItems[2].Text '无线 · Android 13' 'Wireless row still showed mirroring after stop'

    Start-Scrcpy @('-s',$fixture.Address,'--no-window','--no-playback','-r','background.mp4')
    & $refresh
    $row = $lv.Items | Where-Object { $_.Tag.Serial -ceq $fixture.Address }
    $lv.SelectedItems = @($row)
    & $updateButtons
    Assert-Equal $row.SubItems[2].Text '无线 · Android 13  后台录屏中' 'A background recorder was labelled as a mirror'
    Assert-Equal ($btnCast.Enabled -and $btnAll.Enabled -and $btnStop.Enabled) $true 'A background recorder must allow both mirroring and stopping'
    $before = $fixture.Launches.Count
    & (Get-ManagerAction 'castAll')
    Assert-Equal $fixture.Launches.Count ($before + 1) 'Cast all did not open exactly one missing mirror'
    Assert-Equal $scrcpyProcs[-1].Serial $fixture.Address 'Cast all chose the wrong device during background recording'
    Assert-Equal $btnAll.Enabled $false 'Cast all permitted another copy of the new mirror'
}

& {
    function Add-ErrorLog {}
    function Find-ScrcpyWindow([int]$ProcId,[switch]$MatchSdlClass) {
        if ($ProcId -ne 42 -or -not $MatchSdlClass) { throw 'Wrong window lookup' }
        if ($case -eq 'unknown') { throw 'Window enumeration failed' }
        return $handle
    }
    function Stop-ScrcpyGraceful { return @{ Exited=$false; SignalSent=$true } }
    function Show-ResultDialog($Owner,$Title,$Heading,$Body) { $fixture.Dialog=$Body; return 'cancel' }
    foreach ($case in 'closed','visible','starting','unseen','recording','camera','failed','unknown') {
        $fixture.Dialog = ''
        $handle = if ($case -eq 'visible') { [IntPtr]123 } else { [IntPtr]::Zero }
        $proc = [pscustomobject]@{ Id=42; HasExited=$false; Disposed=$false }
        $proc | Add-Member ScriptMethod CloseMainWindow { return $false }
        $proc | Add-Member ScriptMethod WaitForExit { throw 'Still running' }
        $proc | Add-Member ScriptMethod Kill {
            if ($case -eq 'failed') { throw 'Access denied' }
            $this.HasExited=$true
        }
        $proc | Add-Member ScriptMethod Dispose { $this.Disposed=$true }
        $item = [pscustomobject]@{ Proc=$proc; Serial=$otherAddress; Rec=($case -eq 'recording')
            Starting=($case -eq 'starting'); MirrorWindow=@{ Seen=$true; Closed=$true } }
        if ($case -eq 'camera') { $item.MirrorWindow=$null }
        if ($case -eq 'unseen') { $item.MirrorWindow.Seen=$false }
        $scrcpyProcs = [Collections.ArrayList]@($item)
        $result = Stop-DevicesUi $dlg -All -ForExit
        if ($case -eq 'closed') {
            Assert-Equal $fixture.Dialog '' 'Closed mirror unexpectedly prompted during shutdown'
            Assert-Equal ($result.Success -and $proc.Disposed -and $proc.HasExited) $true 'Left a stale process behind'
        } else {
            Assert-Equal ($result.Cancelled -and -not $proc.HasExited) $true "Unsafe stop for $case"
            Assert-Equal ($fixture.Dialog -match '视频文件') ($case -eq 'recording') "Wrong recording warning for $case"
        }
    }
}

'PASS USB-to-wireless mirroring regression on PowerShell ' + $PSVersionTable.PSVersion
