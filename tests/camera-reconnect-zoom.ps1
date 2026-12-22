$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join [Environment]::NewLine) }
foreach ($name in @('Resume-CameraSession','Read-CamZoom','Start-CamProc','Start-Scrcpy',
        'Test-SettingsZoom','Split-WindowsArguments','Fm-WinArg','Remove-CamSession','Format-Zoom','Test-LaunchTarget','Get-CameraSizes','Test-CommandSuccess',
        'New-SegSwitch','Enable-DoubleBuffer','New-Lbl','New-Caption','New-Combo','New-Chk','Get-CamRemembered','Get-CamZoom')) {
    $definition = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
    }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Check($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('scrcpy-camera-' + [guid]::NewGuid().ToString('N'))
$stdout = Join-Path $testRoot 'stdout.log'
$stderr = Join-Path $testRoot 'stderr.log'
$culture = [Threading.Thread]::CurrentThread.CurrentCulture
$launches = [Collections.Generic.List[string]]::new()
$scrcpyProcs = [Collections.ArrayList]::new()
$script:camSessions = [Collections.ArrayList]::new()
$script:closeState = @{ InProgress=$false }
$script:deviceScanState = @{ Closing=$false }
$script:showTempHint = {}
$settings = @{ extraArgs=''; showConsole=$false }
$snapshot = @{ Success=$true; Devices=@('test-phone') }
$saved = @{}
$exe = 'fixture-scrcpy'

function Get-FriendlyName { return '' }
function Get-NulStdin { return 'NUL' }
function Release-ExitedProcess { param($Process) }
function Test-ProcessExited { param($Process) return $Process.HasExited }
function Set-CamZoom { param($Serial, $Facing, $Zoom) $saved.Zoom = $Zoom }
function Save-Settings { $saved.Written = $true }
function Start-Process {
    param($FilePath, [string]$ArgumentList, $WorkingDirectory, [switch]$PassThru, $WindowStyle,
        $RedirectStandardError, $RedirectStandardOutput, $RedirectStandardInput)
    $launches.Add($ArgumentList)
    # The real launch truncates the same log, so subsequent reconnects cannot read the previous value from disk.
    [IO.File]::WriteAllText($RedirectStandardOutput, '')
    $process = [pscustomobject]@{ HasExited=$true; HandleCaptured=$false }
    $process | Add-Member ScriptProperty Handle {
        $this.HandleCaptured = $true
        return [IntPtr]1
    }
    return $process
}
function Assert-Reconnect($Session, [string]$Zoom, [string]$Label) {
    $before = $launches.Count
    Resume-CameraSession $Session $snapshot
    Check ($launches.Count -eq ($before + 1)) "$Label did not launch scrcpy exactly once"
    Check $Session.Proc.HandleCaptured "$Label did not retain the process handle needed to read the exit code"
    $actual = @(Split-WindowsArguments $launches[$before])
    $zoomArgs = @($actual | Where-Object { $_ -eq '--camera-zoom' -or $_ -like '--camera-zoom=*' })
    Check ($zoomArgs[-1] -ceq "--camera-zoom=$Zoom") (
        "$Label expected --camera-zoom=$Zoom, received [$($actual -join ' ')]")
    Check (@($actual | Where-Object { $_ -eq '--camera-size=1920x1080' }).Count -eq 1) "$Label lost the capture size"
    Check (@($actual | Where-Object { $_ -eq '--no-audio' }).Count -eq 1) "$Label lost the audio setting"
}

try {
    [void][IO.Directory]::CreateDirectory($testRoot)
    [Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]::GetCultureInfo('de-DE')
    $session = [pscustomobject]@{
        Serial='test-phone'; Facing='back'; Stopped=$false; Proc=$null; OutFile=$stdout; ErrFile=$stderr
        LastZoom=$null; StartedAt=[datetime]::MinValue
        Args=@('-s','test-phone','--video-source=camera','--camera-size=1920x1080','--camera-zoom=1.2','--no-audio')
    }
    [void]$script:camSessions.Add($session)

    Assert-Reconnect $session '1.2' 'Missing log on first reconnect'
    [IO.File]::WriteAllLines($stdout, [string[]]@(
        '[server] INFO: Set camera zoom: 1.2'
        '[server] INFO: Set camera zoom: 3.1640973'
        '[server] INFO: Set camera zoom: 2.5.1'
        '[server] INFO: Set camera zoom: 4.9broken'
        '[server] INFO: Set camera zoom: 0'
        '[server] INFO: Set camera zoom: -4'
        '[server] INFO: Set camera zoom: Infinity'
        'INFO: Device disconnected'
    ))
    Assert-Reconnect $session '3.1640973' 'Latest valid zoom'
    Assert-Reconnect $session '3.1640973' 'Empty log after reconnect'
    [IO.File]::WriteAllText($stdout, '[server] INFO: Set camera zoom: NaN')
    Assert-Reconnect $session '3.1640973' 'Invalid log after reconnect'

    $settings.extraArgs = '--camera-zoom 5 --window-title="Living Room"'
    [IO.File]::WriteAllText($stdout, '[server] INFO: Set camera zoom: 1.0')
    Assert-Reconnect $session '1.0' 'Return to 1x with a custom initial zoom'
    $actual = @(Split-WindowsArguments $launches[$launches.Count - 1])
    Check ($actual -ccontains '--window-title=Living Room') 'Reconnect lost an unrelated custom option'

    $settings.extraArgs = '--window-title "--camera-zoom=literal"'
    Assert-Reconnect $session '1.0' 'Custom title resembling a zoom option'
    $actual = @(Split-WindowsArguments $launches[$launches.Count - 1])
    Check ($actual[([array]::IndexOf($actual, '--window-title') + 1)] -ceq '--camera-zoom=literal') 'Reconnect changed the custom title value'

    $settings.extraArgs = ''
    $session.Args = @($session.Args | Where-Object { $_ -notlike '--camera-zoom=*' })
    $session.LastZoom = $null
    [IO.File]::WriteAllText($stdout, '[server] INFO: Set camera zoom: 0.65')
    Assert-Reconnect $session '0.65' 'Zoom below 1x after starting at default zoom'

    [IO.File]::WriteAllText($stdout, '[server] INFO: Set camera zoom: 2.78231')
    Remove-CamSession $session
    Check ($saved.Written -and $saved.Zoom -ceq '2.8') 'Session cleanup changed the remembered zoom precision'
} finally {
    [Threading.Thread]::CurrentThread.CurrentCulture = $culture
    [IO.File]::Delete($stdout)
    if ([IO.Directory]::Exists($testRoot)) { [IO.Directory]::Delete($testRoot) }
}

Write-Host 'Camera reconnect zoom regression passed.'

function Invoke-MainFlow {
    param([scriptblock]$Body, $Source, [switch]$WithDevices, [switch]$Launch)
    & $Body @('test-camera')
}
function Resolve-TargetForFeature { return 'test-camera' }
function Invoke-UiCommand { return $cameraList }
function Show-ResultDialog { param($Owner, $Title, $Heading) $cameraDialog.Tag = $Heading }
function Set-CardStyle {}
function New-PrimaryBtn { return [Windows.Forms.Button]::new() }
function New-Dialog {
    $dialog = [pscustomobject]@{ AcceptButton=$null; Controls=$cameraDialog.Controls }
    $dialog | Add-Member ScriptMethod ShowDialog { return [Windows.Forms.DialogResult]::Cancel }
    return $dialog
}
function New-EscCancel {
    # Exercise the real WinForms handler without showing a modal window or opening scrcpy.
    if ($singleFront) {
        Check (($segFacing.SegState.Values -join '|') -ceq 'front' -and $camState.Facing -ceq 'front') 'An unavailable rear lens remained selectable'
        Assert-CameraControls @('1280x720', '960x540') '960x540' 1.5 3 2
        $cameraDialog.Tag = $true
        return
    }
    Assert-CameraControls @('1920x1080', '1600x900') '1600x900' 1 8 4
    $onMouseClick = [Windows.Forms.Control].GetMethod('OnMouseClick', [Reflection.BindingFlags]'Instance,NonPublic')
    $frontClick = [Windows.Forms.MouseEventArgs]::new('Left', 1, $segFacing.Width - 1, 1, 0)
    $onMouseClick.Invoke($segOrient, @($frontClick))
    Check ($capPreview.Text -ceq '预览 900 × 1600 · 9:16') 'Portrait dimensions missing'
    $cbRes.SelectedIndex = 0
    Check ($capPreview.Text -ceq '预览 1080 × 1920 · 9:16' -and $cbRes.Text -like '*1080p*' -and $cbRes.Vals[0] -ceq '1920x1080') 'Resolution label changed capture size or failed to update preview'
    $onMouseClick.Invoke($segOrient, @([Windows.Forms.MouseEventArgs]::new('Left', 1, 1, 1, 0)))
    $onMouseClick.Invoke($segFacing, @($frontClick))
    Check ($camState.Facing -ceq 'front') 'Camera selection did not change to front'
    Assert-CameraControls @('1280x720', '960x540') '960x540' 1.5 3 2

    $backClick = [Windows.Forms.MouseEventArgs]::new('Left', 1, 1, 1, 0)
    $onMouseClick.Invoke($segFacing, @($backClick))
    Check ($camState.Facing -ceq 'back') 'Camera selection did not change back to rear'
    Assert-CameraControls @('1920x1080', '1600x900') '1600x900' 1 8 4
    $cameraDialog.Tag = $true
}
function Assert-CameraControls($Sizes, $Selected, $MinZoom, $MaxZoom, $Zoom) {
    Check (($cbRes.Vals -join '|') -ceq ($Sizes -join '|')) 'Camera resolution choices did not follow the lens'
    Check ($cbRes.Vals[$cbRes.SelectedIndex] -ceq $Selected) 'Camera resolution did not restore the lens preference'
    Check ($nudZoom.Minimum -eq $MinZoom -and $nudZoom.Maximum -eq $MaxZoom) 'Camera zoom bounds did not follow the lens'
    Check ($nudZoom.Value -eq $Zoom) 'Camera zoom did not restore the lens preference'
    Check ($capZoom.Text -ceq "$(Format-Zoom $MinZoom)–$(Format-Zoom $MaxZoom)×") 'Lens zoom range label is stale'
    Check ($capPreview.Text -ceq ('预览 ' + $Selected.Replace('x',' × ') + ' · 16:9')) 'Preview dimensions did not follow the lens'
}

$cameraClick = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
    $node.Member.Value -eq 'Add_Click' -and $node.Expression.VariablePath.UserPath -eq 'btnCamera'
}, $true).Arguments[0].ScriptBlock.GetScriptBlock()
$settings.camFacing = 'back'
$script:camResByDevice = @{
    'test-camera|back'='1600x900'; 'test-camera|front'='960x540'
    'test-camera|back|zoom'='4'; 'test-camera|front|zoom'='2'
}
$cWhite = [Drawing.Color]::White
$cSoft = $cLine = [Drawing.Color]::LightGray
$cText2 = $cMuted = [Drawing.Color]::Gray
$form = [Windows.Forms.Form]::new()
$cameraDialog = [Windows.Forms.Form]::new()
$tt = [Windows.Forms.ToolTip]::new()
$script:camSizesCache = @{}
$frontLens = "--camera-id=1 (front, 1280x720, zoom-range=[1.5, 3])`n    - 1280x720`n    - 960x540"
$backLens = "--camera-id=0 (back, 1920x1080, zoom-range=[1, 8])`n    - 1920x1080`n    - 1600x900"
$listHeader = '[server] INFO: List of cameras:'
$cameraList = @{ Started=$true; ExitCode=0; Stdout="$listHeader`n$frontLens`n$backLens"; Stderr='' }
try {
    & $cameraClick
    Check ($cameraDialog.Tag -eq $true) 'Camera dialog did not exercise lens switching'

    $script:camSizesCache.Clear()
    $cameraDialog.Tag = $null
    $cameraList.Stdout = "$listHeader`n$frontLens"
    $singleFront = $true
    & $cameraClick
    Check ($cameraDialog.Tag -eq $true) 'A front-only phone did not open its available lens'

    $script:camSizesCache.Clear()
    $cameraDialog.Tag = $null
    $cameraList.Stdout = $listHeader
    & $cameraClick
    Check ($cameraDialog.Tag -ceq '没有可用的前置或后置镜头') 'An empty inventory did not explain why preview was unavailable'
    $script:camSizesCache.Clear()
    $cameraList.Stdout = "[server] List of cameras:`n$frontLens`n$backLens"
    $sizes51 = Get-CameraSizes 'test-camera'
    Check ($sizes51.Listed -and $sizes51.ids['front'] -ceq '1' -and $sizes51.ids['back'] -ceq '0') 'scrcpy 5.1 camera list format without INFO prefix was not parsed'
    $script:camSizesCache.Clear()
    $cameraDialog.Tag = $null
    $cameraList.Stdout = '[server] List of cameras:'
    & $cameraClick
    Check ($cameraDialog.Tag -ceq '没有可用的前置或后置镜头') 'scrcpy 5.1 empty camera inventory did not explain why preview was unavailable'
    $cameraList.ExitCode = 1
    Check (-not (Get-CameraSizes 'test-camera').Listed) 'A failed probe was treated as an empty inventory'
} finally {
    $tt.Dispose()
    $cameraDialog.Dispose()
    $form.Dispose()
}

Write-Host 'Camera lens switching regression passed.'
