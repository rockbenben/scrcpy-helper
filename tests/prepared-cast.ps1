$ErrorActionPreference='Stop'
$tokens=$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'),[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw $errors[0] }
$source=$ast.Find({ param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and
    $n.Value.Contains('public sealed class PreparedCast') },$true)
Add-Type -TypeDefinition $source.Value
$metrics = [Native.CastMetrics]::new()
$metrics.ReadLine('INFO: Renderer: direct3d11')
if ($metrics.Renderer -cne 'direct3d11') { throw 'Actual renderer missing' }
$metrics.ReadLine('INFO: Texture (D3D11VA): 1080x2400')
$metrics.ReadLine('INFO: 42 fps (+1 frames skipped)')
if ($metrics.Summary -ne '42 FPS · 硬件解码' -or $metrics.Details -notlike '*纹理尺寸 1080×2400*D3D11VA*direct3d11*') { throw $metrics.Details }
$metrics.ReadLine('INFO: Texture: 2400x1080')
$metrics.ReadLine('INFO: 0 fps')
if ($metrics.Summary -ne '暂无新帧 · 软件解码' -or $metrics.Details -notlike '0 FPS *2400×1080*' -or $metrics.Details.Contains('D3D11VA')) { throw $metrics.Details }
$metrics.ReadLine('INFO: FPS counter stopped')
if ($metrics.Summary -ne '等待采样 · 软件解码') { throw $metrics.Summary }
foreach ($name in 'Update-PreparedCast','Cancel-PreparedCast','Get-RecordingStatus','Update-StartupStatus') {
    $fn=$ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name },$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}

# Handshake already consumed. Device name + codec, session, config, delta, key frame.
$stream=[byte[]]::new(68) + @(128,0,0,0,0,0,2,0,0,0,4,0) +
    @(64,0,0,0,0,0,0,0,0,0,0,2,1,2) + @(0,0,0,0,0,0,0,0,0,0,0,1,3) +
    @(32,0,0,0,0,0,0,0,0,0,0,3,4,5,6)
foreach ($cut in 1..($stream.Length-1)) {
    $first=[Native.PreparedCast+FirstFrame]::new()
    if ($first.Observe($stream,$cut)) { throw "Partial frame accepted at $cut" }
    $tail=$stream[$cut..($stream.Length-1)]
    if (!$first.Observe($tail,$tail.Length)) { throw "Missed frame at $cut" }
}
$first=[Native.PreparedCast+FirstFrame]::new()
foreach ($i in 0..($stream.Length-1)) {
    if ($first.Observe(@($stream[$i]),1) -ne ($i -eq ($stream.Length-1))) { throw "Fragment $i" }
}
'PASS scrcpy 5.1 video framing'
$gate=@{RecordingOpen=$false; Frame=$false}
$entry=@{ Gate=$gate; StartWatch=@{Elapsed=[timespan]::Zero} }
if ((Get-RecordingStatus $entry) -ne '正在启动录屏') { throw 'False recording before open' }
$gate.RecordingOpen=$true
if ((Get-RecordingStatus $entry) -ne '等待视频首帧') { throw 'File open is not a frame' }
$entry.StartWatch.Elapsed=[timespan]::FromSeconds(10)
if ((Get-RecordingStatus $entry) -notlike '尚未*') { throw 'Missed timeout' }
$gate.Frame=$true
if (Get-RecordingStatus $entry) { throw 'Missed late frame' }
$gate.RecordingOpen=$false
if (!(Get-RecordingStatus $entry)) { throw 'Frame without recorder' }
$entry.Gate=$null
$entry.FileCheck=@{IsCompleted=$true;Result=$true}
if ((Get-RecordingStatus $entry) -ne '录屏文件已有写入') { throw 'Unverified ordinary recording' }
'PASS recording readiness'

$script:retiring=[Collections.ArrayList]::new()
$script:uiState=@{SelectedSerial='usb'}
$script:devInfo=@{usb=@{Ver=15}}
$snapshot=@{Transports=@{usb='7'}}
$settings=[ordered]@{quickStart='cast'}
$script:scrcpyProcs=@()
function Get-LaunchSnapshot { $snapshot }
function New-ScreenLaunch { @{Options=@('-s','usb',$option)} }
function Get-RecordingExtension { 'mp4' }
function Resolve-RecordingPath { @{Mode='prompt'} }
function Start-Scrcpy { throw 'Unsafe preparation' }
foreach ($option in '-w','--power-off-on-close','--show-touches','--keyboard=aoa','--mouse=aoa') {
    $script:prepareOnce=$true
    Update-PreparedCast
}
$option=''
foreach ($key in 'extraArgs','scrcpyPath','adbPath','showConsole') {
    $settings[$key]='enabled'
    $script:prepareOnce=$true
    Update-PreparedCast
    $settings.Remove($key)
}
$settings.quickStart='record'
$script:prepareOnce=$true
Update-PreparedCast
$settings.quickStart='cast'
function Start-Scrcpy { param($Prepare,$Options,$PreparedPath)
    if (![object]::ReferenceEquals($Prepare,$snapshot)) { throw 'Wrong device' }
    $fake=[pscustomobject]@{Serial='usb';Cancelled=$false;Ready=$true}
    $fake | Add-Member ScriptMethod Cancel { $this.Cancelled=$true }
    $script:prepared=@{Cast=$fake;Snapshot=$Prepare;Settings='cast'}
}
foreach ($change in 'settings','device','transport') {
    $script:prepareOnce=$true
    Update-PreparedCast
    if (!$script:prepared) { throw 'Preparation did not start' }
    switch ($change) {
        settings { $settings.quickStart='off' }
        device { $uiState.SelectedSerial='different' }
        transport { $snapshot=@{Transports=@{usb='8'}} }
    }
    Update-PreparedCast
    if ($script:prepared -or !$script:retiring[0].Cancelled) { throw "Stale gate after $change" }
    $script:retiring.Clear()
    $settings.quickStart='cast'
    $uiState.SelectedSerial='usb'
}
'PASS preparation exclusions and invalidation'

# Exercise the actual hand-off in Start-Scrcpy without starting a client.
$start=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-Scrcpy'},$true)
$handoff=$start.Body.EndBlock.Statements | Where-Object {
    $_ -is [Management.Automation.Language.IfStatementAst] -and $_.Extent.Text.StartsWith('if ($script:prepared)')
} | Select-Object -First 1
if (!$handoff) { throw 'Missing hand-off check' }
foreach ($mode in 'noClick','changedArgs','stale','notReady','same') {
    $script:retiring.Clear()
    Start-Scrcpy -Prepare $snapshot
    $cast=$script:prepared.Cast
    $cast | Add-Member Command 'same'
    $cast | Add-Member Clicks 0
    $cast | Add-Member ScriptMethod Activate { $this.Clicks++; return $true }
    $UsePrepared=$snapshot; $cmd='same'; $gate=$null
    switch ($mode) {
        noClick { $UsePrepared=$null }
        changedArgs { $cmd='other' }
        stale { $snapshot=@{Transports=@{usb='11'}} }
        notReady { $cast.Ready=$false }
    }
    . ([scriptblock]::Create($handoff.Extent.Text))
    if ($script:prepared) { throw 'Gate was reused' }
    if ($mode -eq 'same') {
        if ($cast.Clicks -ne 1 -or $gate -ne $cast -or $cast.Cancelled) { throw 'Missed valid click' }
    } elseif ($cast.Clicks -or $gate -or !$cast.Cancelled) { throw "Unexpected activation: $mode" }
}
'PASS click-only hand-off'
