$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join [Environment]::NewLine) }
foreach ($name in @('New-RoundedPath','Draw-Glyph','Start-Scrcpy','Split-WindowsArguments','Fm-WinArg','Test-ProcessExited',
    'Test-ResizableBorderlessSupported','Sync-ResizableFrameWatch','Update-ProcessLifecycle','Get-SessionView',
    'Get-HwDecArgs','Get-DisplayCompatibilityArgs','Get-VideoArgs','Get-AudioArgs','Get-ControlArgs','Get-WindowArgs',
    'Get-MirrorArgs','Get-RecordingArgs','Resolve-RecordingPath','Convert-SettingsValue','Resolve-DisplayIdInput','Parse-DisplayList',
    'Get-VideoEncoders','New-ScreenLaunch','Test-Wireless','Test-TcpAddress','Test-MdnsSerial')) {
    $definition = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
    }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}
function Check($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Assert-Arguments($Actual, $Expected, [string]$Label) {
    Check ($Actual.Count -eq $Expected.Count) "$Label had $($Actual.Count) arguments, expected $($Expected.Count)"
    for ($index = 0; $index -lt $Expected.Count; $index++) {
        Check ([string]::Equals($Actual[$index], $Expected[$index], [StringComparison]::Ordinal)) (
            "$Label argument $index expected [$($Expected[$index])], received [$($Actual[$index])]")
    }
}

$splitCases = @(
    @{ Text=''; Values=@() },
    @{ Text=('  --angle=90' + [char]9 + '--time-limit=300  '); Values=@('--angle=90','--time-limit=300') },
    @{ Text='--window-title="Living Room" --angle=90'; Values=@('--window-title=Living Room','--angle=90') },
    @{ Text='"a b"mid" c" C:\plain\'; Values=@('a bmid c','C:\plain\') },
    @{ Text='--window-title="He said ""hello"""'; Values=@('--window-title=He said "hello"') },
    @{ Text='--push-target="C:\Phone Files\\" ""'; Values=@('--push-target=C:\Phone Files\','') },
    @{ Text='--window-title="A\\\"B"'; Values=@('--window-title=A\"B') },
    @{ Text='--window-title="Still one value'; Values=@('--window-title=Still one value') }
)
foreach ($case in $splitCases) {
    Assert-Arguments @(Split-WindowsArguments $case.Text) $case.Values "Split [$($case.Text)]"
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('scrcpy-argv-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
$argSpy = Join-Path $testRoot 'argument spy.ps1'
$hostExe = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$stdout = Join-Path $testRoot 'stdout.txt'
$stderr = Join-Path $testRoot 'stderr.txt'
$fixture = @{}
$exe = 'fixture-scrcpy'
$form = @{}
function Get-FriendlyName { return 'Test phone' }
& {
    $wait = $ast.Find({ param($n)
        $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Wait-ScrcpyWindow'
    }, $true)
    . ([scriptblock]::Create($wait.Extent.Text))
    function Test-WindowShown($Title,$ProcId) { return $ProcId -eq 123 }
    Check ((Wait-ScrcpyWindow @{ Id=123 } 'Test phone') -eq 'shown') 'Missed a window already visible on the first poll'
}
function Wait-ScrcpyWindow { param($Proc, $Title) $fixture.Title = $Title; return 'shown' }
function Update-ScrcpyResizableFrame { param($Entry) $fixture.FrameEntry = $Entry }
function Start-Process {
    param($FilePath, [string]$ArgumentList, $WorkingDirectory, [switch]$PassThru, $WindowStyle)
    $process = $null
    try {
        Check ($FilePath -eq $exe) 'Raw argument test tried to launch an unexpected executable'
        $command = '-NoProfile -ExecutionPolicy Bypass -File ' + (Fm-WinArg $argSpy) + ' ' + $ArgumentList
        $launch = @{
            FilePath=$hostExe; ArgumentList=$command; WorkingDirectory=$testRoot; PassThru=$true
            WindowStyle='Hidden'; RedirectStandardOutput=$stdout; RedirectStandardError=$stderr
        }
        $process = Microsoft.PowerShell.Management\Start-Process @launch
        # Keep the process handle so Windows PowerShell can read ExitCode after it exits.
        $null = $process.Handle
        Check ($process.WaitForExit(15000)) 'Argument spy timed out'
        Check ($process.ExitCode -eq 0) "Argument spy exited with [$($process.ExitCode)]. $([IO.File]::ReadAllText($stderr))"
        $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([IO.File]::ReadAllText($stdout).Trim()))
        $fixture.Actual = (ConvertFrom-Json -InputObject $json).Arguments
        return [pscustomobject]@{ HasExited=$false; Id=$process.Id }
    } catch {
        $fixture.LaunchError = $_.Exception.Message
    } finally {
        if ($process) {
            if (-not $process.HasExited) { $process.Kill(); [void]$process.WaitForExit(2000) }
            $process.Dispose()
        }
    }
}
try {
    [IO.File]::WriteAllText($argSpy, @'
# Read OS arguments before interpreting PowerShell script parameters.
$argv = @([Environment]::GetCommandLineArgs() | Select-Object -Skip 6)
$json = ConvertTo-Json -InputObject @{ Arguments=$argv } -Compress
[Console]::WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)))
'@)
    $launchCases = @(
        @{
            Extra='--window-title="Living Room" --angle=90'; Title='Living Room'; Rec=$false; RecBg=$false
            Values=@('-s','test-device','--window-title=Living Room','--angle=90')
        },
        @{
            Extra='--window-title "房间 \"东\"" --record="C:\My Videos\clip.mp4" --push-target="C:\Phone Files\\" ""'
            Title='房间 "东"'; Rec=$true; RecBg=$false; BuiltInTitle='--window-title=Test phone · App'
            Values=@('-s','test-device','--window-title=Test phone · App','--window-title','房间 "东"',
                '--record=C:\My Videos\clip.mp4','--push-target=C:\Phone Files\','')
        },
        @{
            Extra='--window-borderless'; Title='Test-phone'; Rec=$false; RecBg=$false
            Values=@('-s','test-device','--window-borderless','--window-title=Test-phone')
        },
        @{
            Extra='--record="C:\My Videos\bg.mp4" --no-window --no-playback'
            Title=$null; Rec=$true; RecBg=$true; BuiltInTitle=''
            Values=@('-s','test-device','--record=C:\My Videos\bg.mp4','--no-window','--no-playback','--window-title=Test-phone · 录制')
        },
        @{
            Extra='--no-window -r audio.mp4'; Title=$null; Rec=$true; RecBg=$true; Audio=$true
            Values=@('-s','test-device','--no-window','-r','audio.mp4','--window-title=Test-phone · 录制')
        },
        @{
            Extra='-N -rclip.mp4'; Title='Test-phone · 录制'; Rec=$true; RecBg=$false; Audio=$false
            Values=@('-s','test-device','-N','-rclip.mp4','--window-title=Test-phone · 录制')
        },
        @{
            Extra='--window-title --no-audio-playback -n'; Title='--no-audio-playback'; Rec=$false; RecBg=$false; Audio=$true
            Values=@('-s','test-device','--window-title','--no-audio-playback','-n')
        },
        @{
            Extra='--vd-name --no-window'; Title='Test-phone'; Rec=$false; RecBg=$false; Audio=$true
            Values=@('-s','test-device','--vd-name','--no-window','--window-title=Test-phone')
        }
    )
    foreach ($case in $launchCases) {
        $fixture.Clear()
        $settings = @{ extraArgs=$case.Extra; showConsole=$false }
        $scrcpyProcs = [Collections.ArrayList]::new()
        Start-Scrcpy @('-s','test-device','',$case.BuiltInTitle)
        Check (-not $fixture.LaunchError) "Argument spy failed: $($fixture.LaunchError)"
        Assert-Arguments $fixture.Actual $case.Values 'Child process'
        if ($null -ne $case.Title) { Check ($fixture.Title -ceq $case.Title) 'Startup used the wrong window title' }
        else { Check (-not $fixture.ContainsKey('Title')) 'Background playback unexpectedly waited for a window' }
        Check ($scrcpyProcs.Count -eq 1 -and $scrcpyProcs[0].Rec -eq $case.Rec -and $scrcpyProcs[0].RecBg -eq $case.RecBg) 'Process registration did not use the parsed options'
        if ($case.ContainsKey('Audio')) { Check ($scrcpyProcs[0].Audio -eq $case.Audio) "Wrong audio playback state for [$($case.Extra)]" }
        Check (-not $fixture.FrameEntry) 'Custom arguments alone opted the session into helper resizing'
    }

    $watchTick = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
        $node.Member.Value -ceq 'Add_Tick' -and $node.Expression.Extent.Text -ceq '$script:camWatch' -and
        $node.Arguments[0] -is [Management.Automation.Language.ScriptBlockExpressionAst]
    }, $true).Arguments[0].ScriptBlock.GetScriptBlock()
    $script:camWatch = [pscustomobject]@{ Enabled=$false }
    $script:camWatch | Add-Member ScriptMethod Start { $this.Enabled=$true }
    $script:camWatch | Add-Member ScriptMethod Stop { $this.Enabled=$false }
    $syncLiveSession = { $fixture.Refreshes++ }
    $scrcpyProcs.Clear()
    try {
        Start-Scrcpy @('--no-window')
        Check $script:camWatch.Enabled 'Background session did not start the lifecycle timer'
        & $watchTick
        Check ($script:camWatch.Enabled -and $fixture.Refreshes -eq 1) 'Active session was not refreshed exactly once'
        $scrcpyProcs.Clear()
        $script:camSessions = @(@{ Reconnecting=$true })
        & $watchTick
        Check $script:camWatch.Enabled 'The timer stopped during camera reconnect'
        $script:camSessions = @()
        & $watchTick
        Check (-not $script:camWatch.Enabled -and $fixture.Refreshes -eq 3) 'The last session did not refresh the UI and stop the timer'
        Start-Scrcpy @('--no-window')
        Check $script:camWatch.Enabled 'A new session did not restart the idle timer'
    } finally { $script:camWatch = $null }

    $settings = @{
        maxSize=0; maxFps=0; bitRate=0; videoCodec=''; crop=''; hwDec=''; ignoreEncoderConstraints=$false
        displayId=''; vdName=''
        audioOn=$true; audioSource=''; audioCodec=''
        noControl=$false; stayAwake=$true; screenOff=$true
        fullscreen=$false; onTop=$true; borderless=$true
        recTimeLimit=120; recBackground=$false; recDir=''; extraArgs=''; showConsole=$false
    }
    $listing = @'
    --video-codec=h264 --video-encoder=c2.qti.avc.encoder             (hw) [vendor]
    --video-codec=h264 --video-encoder=c2.qti.avc.encoder             (hw)
    --video-codec=h264 --video-encoder=OMX.google.h264.encoder (sw) (alias for c2.android.avc.encoder)
    --video-codec=h265 --video-encoder=c2.qti.hevc.encoder
    --audio-codec=opus --audio-encoder=c2.android.opus.encoder (sw)
'@
    Assert-Arguments @(Get-VideoEncoders $listing '' -WithType) @('c2.qti.avc.encoder (hw)','OMX.google.h264.encoder (sw)') 'Default codec'
    Assert-Arguments @(Get-VideoEncoders $listing h265) @('c2.qti.hevc.encoder') 'Explicit codec'
    Check ((Convert-SettingsValue videoEncoder 'bad --option' '') -ceq '') 'Malformed encoder setting accepted'
    $settings.videoEncoder = 'c2.qti.avc.encoder'
    $settings.encoderSerial = 'usb-1'
    $settings.encoderCodec = 'h264'
    $encoderArg = '--video-encoder=c2.qti.avc.encoder'
    Check ((New-ScreenLaunch 'usb-1').Options -ccontains $encoderArg) 'Mirror lost matching encoder'
    Check ((New-ScreenLaunch 'usb-1' 'C:\rec\a.mp4').Options -ccontains $encoderArg) 'Recording lost matching encoder'
    Check ((New-ScreenLaunch 'usb-2').Options -cnotcontains $encoderArg) 'Encoder leaked to another device'
    $settings.videoCodec = 'h265'
    Check ((New-ScreenLaunch 'usb-1').Options -cnotcontains $encoderArg) 'Encoder leaked to another codec'
    $settings.videoCodec = ''
    $settings.videoEncoder = ''
    if (-not ('Native.Win' -as [type])) {
        Check (-not (Test-ResizableBorderlessSupported)) 'Resizable borderless unexpectedly reported supported before Native.Win was loaded'
        $fixture.Clear()
        $scrcpyProcs = [Collections.ArrayList]::new()
        Start-Scrcpy (@('-s','usb-1') + @(Get-MirrorArgs -Wireless $false))
        Check (-not $fixture.LaunchError) "Argument spy failed: $($fixture.LaunchError)"
        Check ($fixture.Actual -ccontains '--window-borderless' -and -not $fixture.FrameEntry) 'Mirror did not fall back to native borderless when Native.Win was absent'
    }

    function Test-ResizableBorderlessSupported { return [bool]$fixture.ResizableSupported }
    $script:frameWatch = [pscustomobject]@{ Enabled=$false }
    $script:frameWatch | Add-Member ScriptMethod Start { $this.Enabled = $true }
    $script:frameWatch | Add-Member ScriptMethod Stop  { $this.Enabled = $false }

    $fixture.Clear()
    $fixture.ResizableSupported = $false
    $scrcpyProcs = [Collections.ArrayList]::new()
    Start-Scrcpy (@('-s','usb-1') + @(Get-MirrorArgs -Wireless $false))
    Check (-not $fixture.LaunchError) "Argument spy failed: $($fixture.LaunchError)"
    Check ($fixture.Actual -ccontains '--window-borderless' -and -not $fixture.FrameEntry -and -not $script:frameWatch.Enabled) 'Mirror did not keep native borderless when support check failed'

    $fixture.ResizableSupported = $true
    $scrcpyProcs = [Collections.ArrayList]::new()
    Assert-Arguments @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\a.MP4' -Wireless $false) @(
        '-s','usb-1','-r','C:\rec\a.MP4','--record-format=mp4','--turn-screen-off','-w','--time-limit=120','--always-on-top','--window-borderless'
    ) 'Windowed USB recording arguments'

    $fixture.Clear()
    $fixture.ResizableSupported = $true
    $scrcpyProcs = [Collections.ArrayList]::new()
    $settings.extraArgs = '--window-borderless'
    Start-Scrcpy (@('-s','usb-1') + @(Get-MirrorArgs -Wireless $false))
    Check (-not $fixture.LaunchError) "Argument spy failed: $($fixture.LaunchError)"
    Check ($fixture.Actual -ccontains '--turn-screen-off') 'The mirror did not request screen off'
    Check ($fixture.Actual -cnotcontains '--window-borderless') 'The mirror retained native borderless mode'
    Check ($fixture.FrameEntry -eq $scrcpyProcs[0] -and $script:frameWatch.Enabled) 'The mirror did not register a resizable frame or start frameWatch'
    $settings.extraArgs = ''

    $settings.keyboard = 'aoa'
    $settings.mouse = 'aoa'
    Assert-Arguments @(Get-ControlArgs -Wireless $false) @('--keyboard=aoa','--mouse=aoa','--turn-screen-off','-w') 'USB mirror with USB-only input'
    Assert-Arguments @(Get-ControlArgs -Wireless $true) @('--turn-screen-off','--keep-active') 'Wireless mirror with saved USB-only input'
    $settings.mouse = 'uhid'
    Assert-Arguments @(Get-ControlArgs -Wireless $true) @('--mouse=uhid','--turn-screen-off','--keep-active') 'Wireless mirror with mixed input settings'

    $settings.keyboard = 'uhid'
    $settings.mouse = 'uhid'
    $settings.gamepad = $true
    $settings.showTouches = $true
    $settings.powerOffOnClose = $true
    $recordingArgs = @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\a.mp4' -Wireless $false)
    Start-Scrcpy $recordingArgs -Recording
    Check (-not $fixture.LaunchError) "Argument spy failed: $($fixture.LaunchError)"
    Assert-Arguments $fixture.Actual @(
        '-s','usb-1','-r','C:\rec\a.mp4','--record-format=mp4','--keyboard=uhid','--mouse=uhid','--gamepad=uhid','--no-power-on','--show-touches','-w','--time-limit=120','--always-on-top',
        '--window-title=Test-phone · 录制','--no-audio-playback'
    ) 'Recording alongside a screen-off mirror'
    Check (-not $scrcpyProcs[1].Audio -and $scrcpyProcs[1].Rec) 'Muted preview should still record audio without counting as a playing window'
    Check ($fixture.FrameEntry -eq $scrcpyProcs[1]) 'Recording preview did not register a resizable frame'
    $scrcpyProcs[1].Proc.HasExited = $true

    $settings.keyboard = 'aoa'
    Assert-Arguments @(Get-RecordingArgs -Serial '192.0.2.5:5555' -Path 'C:\rec\b.MkV' -Wireless $true) @(
        '-s','192.0.2.5:5555','-r','C:\rec\b.MkV','--record-format=mkv','--mouse=uhid','--gamepad=uhid','--turn-screen-off','--show-touches','--keep-active','--time-limit=120','--always-on-top','--window-borderless'
    ) 'Wireless recording with USB-only keyboard mode and a mirror on another device'
    $settings.keyboard = 'uhid'

    $settings.recBackground = $true
    $settings.screenOff = $false
    Assert-Arguments @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\c.mp4' -Wireless $false) @(
        '-s','usb-1','-r','C:\rec\c.mp4','--record-format=mp4','--no-power-on','-w','--time-limit=120','--no-window','--no-playback'
    ) 'Background recording after changing the screen-off setting during mirroring'

    $settings.screenOff = $true
    $scrcpyProcs[0].Proc.HasExited = $true
    Sync-ResizableFrameWatch
    Check (-not $script:frameWatch.Enabled) 'frameWatch stayed enabled after all resizable borderless sessions exited'
    Assert-Arguments @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\c.mp4' -Wireless $false) @(
        '-s','usb-1','-r','C:\rec\c.mp4','--record-format=mp4','--turn-screen-off','-w','--time-limit=120','--no-window','--no-playback'
    ) 'Background recording after the mirror exited'

    $settings.recBackground = $false
    $settings.noControl = $true
    Assert-Arguments @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\d.mp4' -Wireless $false) @(
        '-s','usb-1','-r','C:\rec\d.mp4','--record-format=mp4','--no-control','--time-limit=120','--always-on-top','--window-borderless'
    ) 'Read-only preview recording arguments'
    $settings.recBackground = $true
    Assert-Arguments @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\d.mp4' -Wireless $false) @(
        '-s','usb-1','-r','C:\rec\d.mp4','--record-format=mp4','--no-control','--time-limit=120','--no-window','--no-playback'
    ) 'No-control recording arguments'

    $fixture.Clear()
    Start-Scrcpy @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\d.mp4' -Wireless $false) -Recording
    Check (-not $fixture.LaunchError -and $scrcpyProcs[2].RecBg) 'Background recording did not start in background mode'
    Check (-not $scrcpyProcs[2].MirrorWindow) 'Background recording was tracked as a mirror window'
    Check (-not $fixture.FrameEntry -and -not $fixture.Title) 'Background recording registered or waited for a resizable frame'

    $fixture.Clear()
    $fixture.ResizableSupported = $true
    $settings.borderless = $false
    Start-Scrcpy (@('-s','usb-1') + @(Get-MirrorArgs -Wireless $false))
    Check (-not $fixture.LaunchError -and -not $fixture.FrameEntry -and -not $script:frameWatch.Enabled) 'The mirror did not honor the unchecked borderless setting'

    $settings.displayId = '0'
    $settings.vdName = 'My Display'
    $mirrorWith51 = @(Get-MirrorArgs -Wireless $false)
    Check ($mirrorWith51 -ccontains '--display-id=0' -and $mirrorWith51 -ccontains '--vd-name=My Display') 'Get-MirrorArgs did not include displayId=0 or vdName'
    $recWith51 = @(Get-RecordingArgs -Serial 'usb-1' -Path 'C:\rec\e.mp4' -Wireless $false)
    Check ($recWith51 -ccontains '--display-id=0' -and $recWith51 -ccontains '--vd-name=My Display') 'Get-RecordingArgs did not include displayId=0 or vdName'
    $fixture.Clear()
    $settings.displayId = '2'
    $scrcpyProcs = [Collections.ArrayList]::new()
    Start-Scrcpy (@('-s','usb-1') + @(Get-MirrorArgs -Wireless $false))
    Check (-not $fixture.LaunchError -and $fixture.Actual -ccontains '--display-id=2' -and $fixture.Actual -ccontains '--vd-name=My Display') 'Start-Scrcpy did not pass display-id and quoted vd-name cleanly'
    $settings.displayId = ''
    $settings.vdName = ''

    $parsed51 = Parse-DisplayList @"
[server] List of displays:
    --display-id=0    (1080x2340 420dpi, internal, "Built-in Screen")
    --display-id=2    (1920x1080 160dpi, virtual, "Desktop")
    --display-id=3    (1920x1080, virtual, "scrcpy")
    --display-id=4    (1080x2340)
    --display-id=5    (display info unavailable)
    --display-id=6    (2560x1440 160dpi, external, "Dell Monitor (HDMI), Left")
    --display-id=7    (1920x1080 160dpi, "Custom")
"@
    Check ($parsed51.Listed -and $parsed51.Displays.Count -eq 7) 'Parse-DisplayList missed displays in scrcpy 5.1 output'
    Check ($parsed51.Displays[0].Id -ceq '0' -and $parsed51.Displays[0].Label -ceq '0 · 1080x2340 420dpi · 内置 · Built-in Screen') 'Built-in display label mismatch'
    Check ($parsed51.Displays[1].Id -ceq '2' -and $parsed51.Displays[1].Label -ceq '2 · 1920x1080 160dpi · 虚拟 · Desktop') 'Virtual display label mismatch'
    Check ($parsed51.Displays[2].Id -ceq '3' -and $parsed51.Displays[2].Dpi -ceq '' -and $parsed51.Displays[2].Label -ceq '3 · 1920x1080 · 虚拟 · scrcpy') 'Mirroring-only display without DPI misparsed'
    Check ($parsed51.Displays[3].Id -ceq '4' -and $parsed51.Displays[3].Label -ceq '4 · 1080x2340') 'Fallback dumpsys display format misparsed'
    Check ($parsed51.Displays[4].Unavailable -and $parsed51.Displays[4].Label -ceq '5 · 信息不可用') 'Unavailable display info misparsed'
    Check ($parsed51.Displays[5].Name -ceq 'Dell Monitor (HDMI), Left' -and $parsed51.Displays[5].Label -ceq '6 · 2560x1440 160dpi · 外接 · Dell Monitor (HDMI), Left') 'Display name with parentheses and comma misparsed'
    Check ($parsed51.Displays[6].Type -ceq '' -and $parsed51.Displays[6].Name -ceq 'Custom' -and $parsed51.Displays[6].Label -ceq '7 · 1920x1080 160dpi · Custom') 'Unknown display type with name misparsed'
    $parsed50 = Parse-DisplayList "[server] INFO: List of displays:`n    --display-id=0    (1080x2340)"
    Check ($parsed50.Listed -and $parsed50.Displays.Count -eq 1 -and $parsed50.Displays[0].Id -ceq '0') 'Legacy scrcpy 5.0 display list header misparsed'
    $parsedEmpty = Parse-DisplayList "[server] List of displays:`n    (none)"
    Check ($parsedEmpty.Listed -and $parsedEmpty.Displays.Count -eq 0) 'Empty display list misparsed'

    Check ((Resolve-DisplayIdInput '') -ceq '') 'Empty displayId did not resolve to default'
    Check ((Resolve-DisplayIdInput '默认（主屏幕）') -ceq '') 'Default displayId label did not resolve to empty'
    Check ((Resolve-DisplayIdInput '0') -ceq '0') 'DisplayId 0 did not preserve zero'
    Check ((Resolve-DisplayIdInput '02') -ceq '2') 'Leading zero displayId was not normalized'
    Check ((Resolve-DisplayIdInput '2 · 1920x1080 160dpi · 虚拟 · Desktop') -ceq '2') 'Dropdown display label did not extract id'
    Check ($null -eq (Resolve-DisplayIdInput 'abc') -and $null -eq (Resolve-DisplayIdInput '-1') -and $null -eq (Resolve-DisplayIdInput '999999999999')) 'Invalid displayId was accepted'

    $scrcpyProcs = [Collections.ArrayList]::new()
    $settings.videoBuffer = 80
    $settings.customAudioBuffer = $true
    $settings.audioBuffer = 0
    $settings.renderDriver = 'direct3d11'
    Start-Scrcpy @('-s','usb-1','--no-audio-playback')
    Check ($fixture.Actual -contains '--video-buffer=80' -and $fixture.Actual -contains '--render-driver=direct3d11' -and !($fixture.Actual -match '^--audio-buffer')) 'Muted video playback options'
    Start-Scrcpy @('-s','usb-1')
    Check ($fixture.Actual -contains '--audio-buffer=0') 'Explicit zero audio buffer missing'
    Check (-not $fixture.LaunchError -and -not $scrcpyProcs[0].Audio -and $scrcpyProcs[1].Audio) 'A silent first session muted the next mirror'
    Start-Scrcpy @('-s','usb-2','-r','other.mp4') -Recording
    Check ($scrcpyProcs[2].Audio -and $fixture.Actual -cnotcontains '--no-audio-playback') 'A mirror on a different device muted the recording preview'
    Start-Scrcpy @('-s','usb-1') -AudioMode On
    Check ($scrcpyProcs[3].Audio) 'Forced playback was muted by another session'
    Start-Scrcpy @('-s','usb-2','--record=quiet.mp4') -AudioMode Off
    Check (!($fixture.Actual -match '^--audio-buffer') -and $fixture.Actual -contains '--video-buffer=80') 'Muted preview options'
    Check ($scrcpyProcs[4].Rec -and -not $scrcpyProcs[4].Audio -and $fixture.Actual -ccontains '--no-audio-playback' -and
        $fixture.Actual -cnotcontains '--no-audio') 'Explicitly muting the recording preview disabled capture or left playback on'
    & {
        $scrcpyProcs = [Collections.ArrayList]::new()
        Start-Scrcpy @('-s','usb-3','--record=bg.mp4','--no-window','--no-playback')
        Check (!($fixture.Actual -match '^--(audio-buffer|video-buffer|render-driver)')) 'Playback options leaked to silent recording'
        $settings.extraArgs = '--render-driver opengl --audio-buffer=60 --video-buffer=20'
        Start-Scrcpy @('-s','usb-4')
        Assert-Arguments @($fixture.Actual -match '^--(audio-buffer|video-buffer|render-driver)') @('--render-driver','--audio-buffer=60','--video-buffer=20') 'Manual playback overrides'
        $settings.extraArgs = ''
    }
    $settings.videoBuffer = 0
    $settings.customAudioBuffer = $false
    foreach ($driver in 'opengles2','vulkan','gpu') {
        $settings.renderDriver = $driver
        Start-Scrcpy @('-s','usb-1','--no-audio')
        Assert-Arguments @($fixture.Actual -match '^--render-driver') @("--render-driver=$driver") "Renderer $driver"
    }
    $settings.renderDriver = ''

    & {
        $sync = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left.Extent.Text -eq '$syncLiveSession' }, $true)
        . ([scriptblock]::Create($sync.Extent.Text))
        $script:recCardState = @{ Active=$false; Bg=$false }
        $tray = @{}; $miTrayStopAll = @{}; $miTrayStopRec = @{}
        $lblSession = @{}; $btnQuickStop = @{}; $pnlSession = @{}; $layoutMainBody = {}
        $tt = New-Object psobject
        $tt | Add-Member ScriptMethod SetToolTip { param($control,$text) if ([object]::ReferenceEquals($control,$lblSession)) { $fixture.SessionTip = $text } }
        $scrcpyProcs = [Collections.ArrayList]::new()
        $address = '192.0.2.1:5555'
        function Find-ScrcpyWindow([int]$ProcId, [switch]$MatchSdlClass) {
            if ($MatchSdlClass -and $ProcId -eq $visibleId) { return [IntPtr]123 }
            return [IntPtr]::Zero
        }
        function Wait-ScrcpyWindow { return 'timeout' }
        Start-Scrcpy @('-s',$address)
        $visibleId = 0
        & $syncLiveSession
        Check ($pnlSession.Visible) 'Slow startup was mistaken for a closed mirror'
        $visibleId = $scrcpyProcs[0].Proc.Id
        & $syncLiveSession
        Check ($pnlSession.Visible -and $lblSession.Text -like '投屏中*' -and $pnlSession.Tag -ceq 'live-play' -and $btnQuickStop.Text -ceq '■ 停止') 'Visible mirror, session glyph, or single-stop label was missing'
        $script:uiState = @{ SelectedSerial=$address }
        $scrcpyProcs[0] | Add-Member Metrics @{ Summary='暂无新帧 · 硬件解码'; FrameRate='暂无新帧'; Details='0 FPS' }
        & $syncLiveSession
        Check ($lblSession.Text -eq '投屏中 · Test phone · 暂无新帧 · 硬件解码') 'Monitor lost current device'
        $script:uiState.SelectedSerial = 'another-phone'
        & $syncLiveSession
        Check ($lblSession.Text -like '投屏中 · Test phone · *') 'Monitor hid a different device'
        & {
            function Get-FriendlyName($serial) { if ($serial -eq $address) { 'Phone A' } else { 'Phone B' } }
            $scrcpyProcs = [Collections.ArrayList]::new()
            foreach ($id in @($address,'usb-b','usb-c')) {
                [void]$scrcpyProcs.Add(@{ Serial=$id; Proc=@{ Id=123; HasExited=$false }; MirrorWindow=@{ Seen=$true }; Metrics=@{ FrameRate='30 FPS'; Details='30 FPS' } })
            }
            function Update-ProcessLifecycle {}
            & $syncLiveSession
            Check ($lblSession.Text -like '3 个会话*Phone A 30 FPS*Phone B 30 FPS*' -and $btnQuickStop.Text -ceq '■ 全部停止') 'Multiple mirrors lost device names, per-device rates, or multi-stop label'
            Check ($fixture.SessionTip -like '*Phone A*Phone B*usb-b*Phone B*usb-c*点击此栏可按会话单独停止*') 'Missing details or click hint for multi-session strip'
            $btnRecord = [pscustomobject]@{ CardData=@{}; Text='' }
            $btnRecord | Add-Member ScriptMethod Invalidate {}
            $rec = @{ Serial=$address; Proc=@{ Id=456; HasExited=$false }; Rec=$true; RecBg=$true
                RecordPath='C:\clips\demo.mp4'; RecordStatus='正在启动录屏'; RecordClock=@{ Elapsed=[TimeSpan]::FromSeconds(3723) } }
            $scrcpyProcs.Clear()
            [void]$scrcpyProcs.Add($rec)
            & $syncLiveSession
            Check ($lblSession.Text -eq '正在启动录屏 · Phone A' -and $btnRecord.CardData.Sub -eq 'demo.mp4' -and $pnlSession.Tag -ceq 'record') 'Recording startup, name, or session glyph missing'
            $rec2 = @{ Serial='usb-b'; Proc=@{ Id=789; HasExited=$false }; Rec=$true; RecBg=$true
                RecordPath='C:\clips\demo2.mp4'; RecordStatus='正在启动录屏'; RecordClock=@{ Elapsed=[TimeSpan]::FromSeconds(12) } }
            [void]$scrcpyProcs.Add($rec2)
            & $syncLiveSession
            Check ($btnRecord.CardData.Sub -ceq '仅停止 2 路录屏' -and $btnQuickStop.Text -ceq '■ 全部停止') 'Multi-way recording did not refresh record card count or multi-stop label'
            [void]$scrcpyProcs.Remove($rec2)
            & $syncLiveSession
            Check ($btnRecord.CardData.Sub -ceq 'demo.mp4' -and $btnQuickStop.Text -ceq '■ 停止') 'Dropping back to one recording did not restore filename subtitle'
            $mirrorItem = @{ Serial='usb-c'; Proc=@{ Id=999; HasExited=$false }; MirrorWindow=@{ Seen=$true } }
            $scrcpyProcs.Clear()
            [void]$scrcpyProcs.Add($mirrorItem)
            $script:phoneRing = @{ Finished=$false; Phase='playing'; DeviceName='Phone C' }
            & $syncLiveSession
            Check ($pnlSession.Tag -ceq 'bell' -and $btnQuickStop.Text -ceq '■ 全部停止') 'Mixed mirror + ringing did not show bell glyph and multi-stop label'
            $script:phoneRing = $null
            $scrcpyProcs.Clear()
            [void]$scrcpyProcs.Add($rec)
            & $syncLiveSession
            $rec.RecordStatus = '录屏文件已有写入'
            & $syncLiveSession
            Check ($lblSession.Text -eq '后台录屏 · Phone A · 会话用时 01:02:03') 'Background session lost identity or time'
            Check ($fixture.SessionTip -like '*录屏文件已有写入*C:\clips\demo.mp4*') 'Recording details did not include file status and path'
            $rec.RecBg = $false
            $rec.RecordStatus = ''
            & $syncLiveSession
            Check ($lblSession.Text -like '录屏预览 · Phone A*01:02:03') 'Recording preview mislabeled'
            $rec.StopInProgress = $true
            & $syncLiveSession
            Check ($lblSession.Text -eq '正在停止录制 · Phone A') 'Stop status missing'
            $scrcpyProcs.Clear()
            & $syncLiveSession
            Check (!$pnlSession.Visible -and $btnRecord.Text -eq '录制屏幕') 'Recording state left after exit'
        }
        $visibleId = 0
        & $syncLiveSession
        Check (-not $pnlSession.Visible -and $tray.Text -eq 'scrcpy 投屏助手') 'Closed mirror with lingering process still shown as active'
        Check ($miTrayStopAll.Visible -and (Get-SessionView).Serials.Count -eq 1) 'Lost cleanup access to lingering process'
        Check ((Get-SessionView).Mirroring.Count -eq 0) 'Closed mirror blocked recasting'
        Start-Scrcpy @('-s',$address)
        $visibleId = $scrcpyProcs[1].Proc.Id
        & $syncLiveSession
        Check ($pnlSession.Visible -and $scrcpyProcs[1].Audio -and $lblSession.Text -like '投屏中*') 'Stale mirror muted or inflated new session'
    }

    $promptTarget = Resolve-RecordingPath 'mp4' '20261128-053000'
    Check ($promptTarget.Mode -ceq 'prompt') 'Empty recDir did not prompt'
    $missingDir = Join-Path $testRoot 'missing-folder'
    $settings.recDir = $missingDir
    $missingTarget = Resolve-RecordingPath 'mp4' '20261128-053000'
    Check ($missingTarget.Mode -ceq 'missing' -and $missingTarget.Dir -ceq $missingDir) 'Missing recDir did not report missing'

    $recOutDir = Join-Path $testRoot 'recordings'
    [void][IO.Directory]::CreateDirectory($recOutDir)
    $settings.recDir = "  $recOutDir  "
    $fixed1 = Resolve-RecordingPath 'mp4' '20261128-053000'
    $expected1 = Join-Path $recOutDir '录屏-20261128-053000.mp4'
    Check ($fixed1.Mode -ceq 'fixed' -and $fixed1.Path -ceq $expected1) 'Fixed recDir produced wrong file path'
    [IO.File]::WriteAllText($expected1, 'taken')
    $fixed2 = Resolve-RecordingPath 'mp4' '20261128-053000'
    $expected2 = Join-Path $recOutDir '录屏-20261128-053000-2.mp4'
    Check ($fixed2.Mode -ceq 'fixed' -and $fixed2.Path -ceq $expected2) 'Collision suffix was not appended for fixed recDir'

    # Graceful Ctrl+C stop must allow child processes spawned by the target (such as scrcpy -> adb.exe)
    $helperScript = Join-Path $testRoot 'stop-graceful-helper.ps1'
    $helperOut = Join-Path $testRoot 'stop-graceful.json'
    $mainScriptPath = (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1')
    $cmdProc = $null
    try {
        $cmdProc = Microsoft.PowerShell.Management\Start-Process -FilePath 'cmd.exe' -ArgumentList '/c ping -n 10 127.0.0.1 >nul' -WindowStyle Hidden -PassThru
        $null = $cmdProc.Handle
        Start-Sleep -Milliseconds 600
        [IO.File]::WriteAllText($helperScript, @"
param([int]`$TargetPid, [string]`$MainScript, [string]`$OutFile)
`$ErrorActionPreference = 'Stop'
`$t = `$null; `$e = `$null
`$a = [Management.Automation.Language.Parser]::ParseFile(`$MainScript, [ref]`$t, [ref]`$e)
`$conBlock = `$a.Find({ param(`$n) `$n -is [Management.Automation.Language.AssignmentStatementAst] -and `$n.Left.Extent.Text -eq '`$conMembers' }, `$true)
Add-Type -Namespace Native -Name ConIO -MemberDefinition `$conBlock.Right.Expression.Value
foreach (`$fn in @('Test-ProcessExited','Wait-ScrcpyExit','Get-ParentProcessId','Test-ProcessDescendant','Stop-ScrcpyGraceful')) {
    `$def = `$a.Find({ param(`$n) `$n -is [Management.Automation.Language.FunctionDefinitionAst] -and `$n.Name -ceq `$fn }, `$true)
    . ([scriptblock]::Create(`$def.Extent.Text))
}
`$target = [Diagnostics.Process]::GetProcessById(`$TargetPid)
`$ids = New-Object uint32[] 64
[void][Native.ConIO]::FreeConsole()
`$attached = [Native.ConIO]::AttachConsole([uint32]`$TargetPid)
`$cnt = [Native.ConIO]::GetConsoleProcessList(`$ids, 64)
[void][Native.ConIO]::FreeConsole()
`$conPids = @(`$ids | Select-Object -First ([Math]::Min(64,[int]`$cnt)))
`$childPid = @(`$conPids | Where-Object { `$_ -ne `$PID -and `$_ -ne `$TargetPid }) | Select-Object -First 1
`$childIsDesc = if (`$childPid) { Test-ProcessDescendant ([uint32]`$childPid) ([uint32]`$TargetPid) `$target.StartTime } else { `$false }
`$selfIsDesc = Test-ProcessDescendant ([uint32]`$PID) ([uint32]`$TargetPid) `$target.StartTime
`$stopRes = Stop-ScrcpyGraceful `$target 3000 `$null
@{
    Attached = [bool]`$attached
    ChildFound = (`$null -ne `$childPid)
    ChildIsDescendant = [bool]`$childIsDesc
    SelfIsDescendant = [bool]`$selfIsDesc
    SignalSent = [bool]`$stopRes.SignalSent
    Exited = [bool]`$stopRes.Exited
    Error = [string]`$stopRes.Error
} | ConvertTo-Json -Compress | Set-Content -LiteralPath `$OutFile -Encoding UTF8
"@, [Text.UTF8Encoding]::new($true))
        $helperProc = Microsoft.PowerShell.Management\Start-Process -FilePath $hostExe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$helperScript,$cmdProc.Id,$mainScriptPath,$helperOut) -WindowStyle Hidden -PassThru -Wait
        Check ($helperProc.ExitCode -eq 0) "Graceful stop helper failed with exit code $($helperProc.ExitCode)"
        $grace = ConvertFrom-Json ([IO.File]::ReadAllText($helperOut))
        Check ($grace.Attached -and $grace.ChildFound) 'Test target did not attach with a child console process'
        Check ($grace.ChildIsDescendant -and -not $grace.SelfIsDescendant) 'Descendant check misclassified target child or unrelated process'
        Check ($grace.SignalSent -and $grace.Exited -and $grace.Error -ceq '') (
            "Graceful stop failed on process with console child: SignalSent=$($grace.SignalSent) Exited=$($grace.Exited) Error=$($grace.Error)")
    } finally {
        if ($cmdProc) {
            if (-not $cmdProc.HasExited) { $cmdProc.Kill(); [void]$cmdProc.WaitForExit(2000) }
            $cmdProc.Dispose()
        }
    }
} finally {
    foreach ($file in [IO.Directory]::GetFiles($testRoot)) { [IO.File]::Delete($file) }
    foreach ($dir in [IO.Directory]::GetDirectories($testRoot)) { [IO.Directory]::Delete($dir, $true) }
    [IO.Directory]::Delete($testRoot)
}

$winBlock = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Initialize-NativeTypes' }, $true)
Check ($null -ne $winBlock) 'Native.Win block not found in scrcpy-helper.ps1'
. ([scriptblock]::Create($winBlock.Extent.Text))
$dpiBlock = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Initialize-DpiType' }, $true)
. ([scriptblock]::Create($dpiBlock.Extent.Text))
Initialize-DpiType
$dc = [Native.Dpi]::GetDC([IntPtr]::Zero)
try { Check ([Native.Dpi]::GetDeviceCaps($dc, 88) -gt 0) 'Invalid display DPI' }
finally { [void][Native.Dpi]::ReleaseDC([IntPtr]::Zero, $dc) }
$initBlock = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Start-NativeInit' }, $true)
. ([scriptblock]::Create($initBlock.Extent.Text))
Add-Type -AssemblyName System.Drawing
$init = Start-NativeInit
try {
    [void]$init.Worker.EndInvoke($init.Async)
    Check (!$init.Worker.HadErrors) 'Native initialization or drawing warmup failed'
} finally { $init.Worker.Dispose() }
foreach ($nativeType in [Native.ConIO], [Native.PreparedCast]) {
    Check ($nativeType.Assembly -eq [Native.Win].Assembly) "Startup compiled $nativeType separately"
}
Check ([Native.Win]::SupportsResizableBorderless()) 'SupportsResizableBorderless returned false on Windows host'
Check ([Native.Win]::ShouldTriggerBorderlessClose($true, $false, $true, $false, $false, $false)) 'Left Alt + Q did not trigger close'
Check ([Native.Win]::ShouldTriggerBorderlessClose($true, $true, $false, $false, $false, $false)) 'Cached Left Alt + Q did not trigger close'
Check (-not [Native.Win]::ShouldTriggerBorderlessClose($true, $false, $false, $true, $false, $false)) 'Right Alt + Q unexpectedly triggered close'
Check (-not [Native.Win]::ShouldTriggerBorderlessClose($true, $true, $false, $true, $false, $false)) 'Cached Left Alt + Right Alt unexpectedly triggered close'
Check (-not [Native.Win]::ShouldTriggerBorderlessClose($true, $true, $true, $false, $true, $false)) 'Ctrl + Left Alt + Q unexpectedly triggered close'
Check (-not [Native.Win]::ShouldTriggerBorderlessClose($true, $true, $true, $false, $false, $true)) 'Shift + Left Alt + Q unexpectedly triggered close'
Check (-not [Native.Win]::ShouldTriggerBorderlessClose($false, $true, $true, $false, $false, $false)) 'Plain Q unexpectedly triggered close'

# Drive the production callback with stubbed Win32 calls so CI needs neither a desktop nor real input.
$nativeMembers = $winBlock.Find({ param($node)
    $node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$winMembers'
}, $true).Right.Expression.Value
$dragStubs = @{
    EnumWindows = 'public static bool EnumWindows(EnumWinProc callback, System.IntPtr data) { return !TestEnumFailure && callback(TestWindow, data); }'
    IsWindowVisible = 'public static bool IsWindowVisible(System.IntPtr h) { return TestVisible; }'
    GetWindowTextW = 'public static int GetWindowTextW(System.IntPtr h, System.Text.StringBuilder text, int max) { text.Append("Test phone"); return text.Length; }'
    GetWindowThreadProcessId = 'public static uint GetWindowThreadProcessId(System.IntPtr h, out uint pid) { pid = TestProcess; return pid == 0 ? 0u : 1u; }'
    GetAsyncKeyState = 'private static short GetAsyncKeyState(int key) {
        if (key == VK_LMENU && TestLeftAlt) return short.MinValue;
        if (key == VK_CONTROL && TestCtrl) return short.MinValue;
        if (key == VK_SHIFT && TestShift) return short.MinValue;
        return 0;
    }'
    WindowFromPhysicalPoint = 'private static System.IntPtr WindowFromPhysicalPoint(Point point) { return TestWindow; }'
    GetForegroundWindow = 'public static System.IntPtr GetForegroundWindow() { return TestWindow; }'
    GetClassNameW = 'public static int GetClassNameW(System.IntPtr h, System.Text.StringBuilder text, int max) {
        text.Append(TestClass);
        return TestClass.Length;
    }'
    GetWindowInfo = 'private static bool GetWindowInfo(System.IntPtr h, ref WindowInfo info) {
        info.Style = WS_THICKFRAME;
        info.Window = new Rect { Left = 20, Top = 30, Right = 420, Bottom = 830 };
        info.Client = new Rect { Left = 25, Top = 35, Right = 300, Bottom = 300 };
        return true;
    }'
    SetWindowPos = 'private static bool SetWindowPos(System.IntPtr h, System.IntPtr after, int x, int y, int w, int height, uint flags) {
        TestMoveCount++;
        TestX = x;
        TestY = y;
        return true;
    }'
    PostThreadMessageW = 'private static bool PostThreadMessageW(uint thread, uint message, System.IntPtr w, System.IntPtr l) { return true; }'
    CallNextHookEx = 'private static System.IntPtr CallNextHookEx(System.IntPtr h, int code, System.IntPtr w, System.IntPtr l) { return System.IntPtr.Zero; }'
}
foreach ($method in $dragStubs.Keys) {
    $declaration = "(?m)^\[System\.Runtime\.InteropServices\.DllImport\([^\r\n]+\)\][^\r\n]+\b$method\([^\r\n]*\);\r?$"
    Check ([regex]::Matches($nativeMembers, $declaration).Count -eq 1) "Could not stub the Win32 declaration of $method"
    $nativeMembers = [regex]::Replace($nativeMembers, $declaration, $dragStubs[$method])
}
$nativeMembers += @'

private static readonly System.IntPtr TestWindow = new System.IntPtr(456);
public static uint TestProcess = 123;
public static bool TestVisible = true;
public static bool TestEnumFailure;
public static bool TestLeftAlt = true, TestCtrl = false, TestShift = false;
public static int TestMoveCount, TestX, TestY;
public static string TestClass = "SDL_app";
public static void RegisterTextInputForTest() { textInputProcesses.Add(TestProcess); }
public static void ExpireTextInputForTest() { textInputQueuedAt -= System.Diagnostics.Stopwatch.Frequency * 2; }
public static bool HasMoveThreadForTest() { return moveThread != null; }
public static bool SendTextInputKey(int message, int flags) {
    System.IntPtr data = System.Runtime.InteropServices.Marshal.AllocHGlobal(12);
    try {
        System.Runtime.InteropServices.Marshal.WriteInt32(data, 0, 0x77);
        System.Runtime.InteropServices.Marshal.WriteInt32(data, 8, flags);
        return HandleBorderlessClose(0, new System.IntPtr(message), data) == consumed;
    } finally {
        System.Runtime.InteropServices.Marshal.FreeHGlobal(data);
    }
}
public static void RegisterTestWindow() { moveWindows[TestWindow] = TestProcess; }
public static bool SendMouseEvent(int message, int x, int y) {
    System.IntPtr data = System.Runtime.InteropServices.Marshal.AllocHGlobal(8);
    try {
        System.Runtime.InteropServices.Marshal.WriteInt32(data, 0, x);
        System.Runtime.InteropServices.Marshal.WriteInt32(data, 4, y);
        return HandleMoveGesture(0, new System.IntPtr(message), data) == consumed;
    } finally {
        System.Runtime.InteropServices.Marshal.FreeHGlobal(data);
    }
}
'@
Add-Type -Namespace NativeTest -Name BorderlessDrag -MemberDefinition $nativeMembers
Check ([NativeTest.BorderlessDrag]::FindScrcpyWindow(123, 'TEST PHONE', $false) -eq [IntPtr]456) 'Title lookup missed a visible window of the requested process'
Check ([NativeTest.BorderlessDrag]::FindScrcpyWindow(789, 'Test phone', $false) -eq [IntPtr]::Zero) 'Title lookup accepted a window from another process'
Check ([NativeTest.BorderlessDrag]::FindScrcpyWindow(123, 'Test', $false) -eq [IntPtr]::Zero) 'Title lookup accepted a prefix'
Check ([NativeTest.BorderlessDrag]::FindScrcpyWindow(123, '', $true) -eq [IntPtr]456) 'SDL lookup used the title instead of the class'
[NativeTest.BorderlessDrag]::TestEnumFailure = $true
$failed = $false
try { [void][NativeTest.BorderlessDrag]::FindScrcpyWindow(123, '', $true) } catch { $failed = $true }
Check $failed 'A failed window enumeration was treated as proof the window closed'
[NativeTest.BorderlessDrag]::TestEnumFailure = $false
[NativeTest.BorderlessDrag]::TestVisible = $false
Check ([NativeTest.BorderlessDrag]::FindScrcpyWindow(123, 'Test phone', $false) -eq [IntPtr]::Zero) 'Title lookup accepted a hidden window'
[NativeTest.BorderlessDrag]::TestVisible = $true
$mouseMove = 0x0200; $leftDown = 0x0201; $leftUp = 0x0202
[NativeTest.BorderlessDrag]::RegisterTestWindow()
Check ([NativeTest.BorderlessDrag]::SendMouseEvent($leftDown, 110, 120)) 'Left Alt + left button did not start a drag'
Check (-not [NativeTest.BorderlessDrag]::SendMouseEvent($mouseMove, 130, 150)) 'Drag blocked the pointer from moving'
Check ([NativeTest.BorderlessDrag]::TestMoveCount -eq 1 -and [NativeTest.BorderlessDrag]::TestX -eq 40 -and
    [NativeTest.BorderlessDrag]::TestY -eq 60) 'Window did not move with the intercepted button down'
Check ([NativeTest.BorderlessDrag]::SendMouseEvent($leftUp, 130, 150)) 'The intercepted press did not consume its release'
[void][NativeTest.BorderlessDrag]::SendMouseEvent($mouseMove, 140, 160)
Check ([NativeTest.BorderlessDrag]::TestMoveCount -eq 1) 'Window kept moving after the release'

Check ([NativeTest.BorderlessDrag]::SendMouseEvent($leftDown, 110, 120)) 'Another drag did not start'
[NativeTest.BorderlessDrag]::TestLeftAlt = $false
Check (-not [NativeTest.BorderlessDrag]::SendMouseEvent($leftDown, 110, 120)) 'An ordinary press after a missed release was consumed'
[void][NativeTest.BorderlessDrag]::SendMouseEvent($mouseMove, 140, 160)
Check (-not [NativeTest.BorderlessDrag]::SendMouseEvent($leftUp, 140, 160)) 'An ordinary release was consumed'
Check ([NativeTest.BorderlessDrag]::TestMoveCount -eq 1) 'An ordinary press after a missed release left the drag active'

[NativeTest.BorderlessDrag]::TestLeftAlt = $true
foreach ($otherProcess in @(0, 789)) {
    [NativeTest.BorderlessDrag]::TestProcess = 123
    Check ([NativeTest.BorderlessDrag]::SendMouseEvent($leftDown, 110, 120)) 'Could not start the target-loss scenario'
    [NativeTest.BorderlessDrag]::TestProcess = $otherProcess
    [void][NativeTest.BorderlessDrag]::SendMouseEvent($mouseMove, 140, 160)
    Check ([NativeTest.BorderlessDrag]::TestMoveCount -eq 1) 'Drag moved a window after its process disappeared or changed'
    Check (-not [NativeTest.BorderlessDrag]::SendMouseEvent($leftUp, 140, 160)) 'An invalid target left the drag active'
}

[NativeTest.BorderlessDrag]::TestProcess = 123
[NativeTest.BorderlessDrag]::TestLeftAlt = $true
foreach ($mod in @('TestCtrl', 'TestShift')) {
    [NativeTest.BorderlessDrag]::$mod = $true
    Check (-not [NativeTest.BorderlessDrag]::SendMouseEvent($leftDown, 110, 120)) "$mod + Left Alt + left button unexpectedly started a drag"
    [void][NativeTest.BorderlessDrag]::SendMouseEvent($mouseMove, 140, 160)
    Check ([NativeTest.BorderlessDrag]::TestMoveCount -eq 1) "$mod + Left Alt moved the window"
    [NativeTest.BorderlessDrag]::$mod = $false
}

[NativeTest.BorderlessDrag]::TestCtrl = $true
[NativeTest.BorderlessDrag]::TestShift = $true
Check (-not [NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'Shortcut intercepted an unregistered process'
[NativeTest.BorderlessDrag]::RegisterTextInputForTest()
[NativeTest.BorderlessDrag]::TestClass = 'OtherWindow'
Check (-not [NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'Shortcut intercepted a non-SDL window'
[NativeTest.BorderlessDrag]::TestClass = 'SDL_app'
Check (-not [NativeTest.BorderlessDrag]::SendTextInputKey(0x0104, 0x20)) 'Shortcut intercepted an additional Alt modifier'
[NativeTest.BorderlessDrag]::TestShift = $false
Check (-not [NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'Shortcut intercepted Ctrl+F8'
[NativeTest.BorderlessDrag]::TestShift = $true
Check ([NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'Shortcut did not open on Ctrl+Shift+F8'
Check ([NativeTest.BorderlessDrag]::TakeTextInputTarget() -eq [IntPtr]456) 'Shortcut did not capture the foreground SDL window'
Check ([NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'A held shortcut leaked a repeat event'
Check ([NativeTest.BorderlessDrag]::TakeTextInputTarget() -eq [IntPtr]::Zero) 'A held shortcut queued a duplicate dialog'
Check ([NativeTest.BorderlessDrag]::SendTextInputKey(0x0101, 0)) 'Shortcut did not consume its release'
Check ([NativeTest.BorderlessDrag]::SendTextInputKey(0x0100, 0)) 'Second shortcut did not queue'
[NativeTest.BorderlessDrag]::ExpireTextInputForTest()
Check ([NativeTest.BorderlessDrag]::TakeTextInputTarget() -eq [IntPtr]::Zero) 'Stale quick-input trigger was not expired'
Check ([NativeTest.BorderlessDrag]::SendTextInputKey(0x0101, 0)) 'Second shortcut did not consume its release'
$winBounds = [NativeTest.BorderlessDrag]::GetWindowBounds([IntPtr]456)
Check ($winBounds.Count -eq 4 -and $winBounds[0] -eq 20 -and $winBounds[1] -eq 30 -and $winBounds[2] -eq 420 -and $winBounds[3] -eq 830) 'GetWindowBounds did not return expected bounds'
[NativeTest.BorderlessDrag]::UntrackTextInput([NativeTest.BorderlessDrag]::TestProcess)
Check (-not [NativeTest.BorderlessDrag]::HasMoveThreadForTest()) 'UntrackTextInput unexpectedly spawned a hook thread'

'PASS scrcpy command-line argument regression on PowerShell ' + $PSVersionTable.PSVersion
