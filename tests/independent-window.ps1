$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join "`n") }
foreach ($name in @(
    'Start-FreeformWindow','Invoke-FreeformLaunch','Test-CommandSuccess','Get-CommandDetail','Parse-DisplayList',
    'Test-LaunchTarget','Show-NewDisplay','Show-AppPicker','Read-PhoneAppList','Get-AppFavorites','Move-AppFavorite','Add-AppFavorite','Remove-AppFavorite',
    'Get-AppPickerEntries','Get-AppPickerEntryAtIndex','Get-AppPickerSelectionIndex','Get-NewDisplayArgs','Get-DisplayCompatibilityArgs','Get-HwDecArgs',
    'Get-VideoArgs','Get-ControlArgs','New-Lbl','New-Combo','New-Chk','New-Caption','New-Txt',
    'Invoke-UiCommand','Invoke-ShortCommand','Get-BorderlessWindowHelp'
)) {
    $definition = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
    }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}
$click = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
    $node.Member.Value -eq 'Add_Click' -and $node.Expression.VariablePath.UserPath -eq 'btnNd'
}, $true).Arguments[0].ScriptBlock.GetScriptBlock()

function Check($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
$apps = [ordered]@{ 'Test app' = 'com.example.app' }
$script:customApps = [ordered]@{}
$script:hiddenBuiltInApps = @{}
$script:appFavoriteOrder = [Collections.Generic.List[string]]::new()
$script:phoneAppListCache = @{}
$cMuted = $cText2 = [Drawing.Color]::Gray
$cWhite = [Drawing.Color]::White
$form = @{}
$btnNd = @{}
$fixture = @{}

function Invoke-MainFlow {
    param([scriptblock]$Body, $Source, [switch]$WithDevices, [switch]$Launch)
    if ($WithDevices) { $fixture.Scans++; & $Body @('test-device') }
    else { & $Body }
}
function Resolve-TargetForFeature {
    param($Owner, $MinVersion, $Title, $Devices)
    Check ($MinVersion -eq 11 -and $Devices[0] -eq 'test-device') 'Independent window lost device selection'
    return $Devices[0]
}
function New-Dialog {
    param($Title)
    if ($Title -eq '独立窗口') { $fixture.Pickers++ }
    $dialog = [pscustomobject]@{
        Title=$Title; AcceptButton=$null; CancelButton=$null
        Cursor=[Windows.Forms.Cursors]::Default; DialogResult=[Windows.Forms.DialogResult]::Cancel
        Controls=[Collections.ArrayList]::new()
    }
    $dialog | Add-Member ScriptMethod ShowDialog {
        param($Owner)
        if ($fixture.ToggleFixed) {
            $fixed = $this.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -like '固定分辨率*' }
            $fixed.Checked = -not $fixed.Checked
        }
        if ($fixture.ToggleBorderless) {
            $borderless = $this.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -ceq '隐藏电脑窗口标题栏' }
            Check ($borderless.Checked -eq $settings.ndBorderless) 'Independent borderless checkbox did not restore its setting'
            $borderless.Checked = -not $borderless.Checked
        }
        if ($fixture.DialogActions -and $fixture.DialogActions.ContainsKey($this.Title)) {
            & $fixture.DialogActions[$this.Title] $this
        } else { & $this.AcceptButton.Action }
        return $this.DialogResult
    }
    $dialog | Add-Member ScriptMethod Close {}
    if ($Title -eq '独立窗口') { $fixture.Picker = $dialog }
    return $dialog
}
function New-PrimaryBtn {
    param($Text)
    $button = [pscustomobject]@{ Text=$Text; Action=$null; Enabled=$true; Location=$null; DialogResult=$null }
    $button | Add-Member ScriptMethod Add_Click { param($Action) $this.Action = $Action }
    return $button
}
function New-LinkBtn($Text) { New-PrimaryBtn $Text }
function New-SecondaryBtn($Text) { New-PrimaryBtn $Text }
function New-EscCancel {}
function Test-ResizableBorderlessSupported { return $true }
function Get-FriendlyName { return 'Test phone' }
function Get-DevInfo { param($Serial, [switch]$CachedOnly) return @{ Ver=$fixture.Android } }
function Get-DeviceDisplay { return @{ W=1080; H=2340; Dpi=420 } }
function Get-FitWindowArgs { throw 'Independent windows should let scrcpy choose the initial window size' }
function Save-Settings { $fixture.Saves++ }
function Show-ResultDialog {
    param($Owner, $Title, $Heading, $Body)
    $fixture.Message = $Body
    $fixture.Heading = $Heading
    return 'ok'
}
function Start-Scrcpy {
    param([string[]]$Options, [string]$AudioMode, [switch]$PassThru)
    $fixture.Starts++
    $fixture.Options = $Options
    $fixture.AudioMode = $AudioMode
    if ($PassThru) { return $fixture.Proc }
}

foreach ($ignoreLimits in @($false,$true)) {
    foreach ($noControl in @($false,$true)) {
        $settings = @{
            ignoreEncoderConstraints=$ignoreLimits; noControl=$noControl; hwDec='disabled'
            displayId='2'; vdName='WeChatScreen'
            ndSize='1280x720'; ndDpi='240'; ndMode='settings'; ndFixed=$false; ndNoDecor=$true
            ndAudio='on'; audioOn=$false; screenOff=$true; stayAwake=$true
        }
        $fixture = @{ Scans=0; Pickers=0; Starts=0; Saves=0; Message=$null; Picker=$null }
        try {
            & $click
            $normalVideo = @(Get-VideoArgs)
            Check (($normalVideo -contains '--ignore-video-encoder-constraints') -eq $ignoreLimits) 'Normal mirroring lost its encoder setting'
            Check ($normalVideo -contains '--hwdec=disabled') 'Normal mirroring lost its decoder setting'
            Check ($normalVideo -contains '--display-id=2' -and $normalVideo -contains '--vd-name=WeChatScreen') 'Normal mirroring lost displayId or vdName'
            if ($noControl) {
                Check ($fixture.Scans -eq 0 -and $fixture.Pickers -eq 0 -and $fixture.Starts -eq 0 -and $fixture.Saves -eq 0) 'Read-only mode allowed independent-window work'
                Check ($fixture.Message -like '*开启「只投屏，不允许控制手机」时，独立窗口不可用。*') 'Read-only mode did not explain why independent windows are unavailable'
                Check ($settings.noControl -and (@(Get-ControlArgs -Wireless:$true) -join ' ') -eq '--no-control') 'Ordinary read-only mirroring became controllable'
            } else {
                Check ($fixture.Scans -eq 1 -and $fixture.Pickers -eq 1 -and $fixture.Starts -eq 1) 'Independent window did not launch'
                $expected = @('-s','test-device','--hwdec=disabled')
                if ($ignoreLimits) { $expected += '--ignore-video-encoder-constraints' }
                $expected += '--vd-name=WeChatScreen'
                $expected += @('--new-display=1280x720/240','--display-ime-policy=local','--flex-display','--no-vd-system-decorations',
                    '--window-title=Test phone · Test app','--start-app=+com.example.app')
                Check (($fixture.Options -join '|') -ceq ($expected -join '|')) 'Independent window launched with incorrect arguments'
                Check ($fixture.Options -cnotcontains '--display-id=2') 'Independent window unexpectedly included --display-id'
                Check ($fixture.Options -cnotcontains '--window-borderless') 'Existing settings unexpectedly opened a borderless independent window'
                Check ($fixture.AudioMode -eq 'on') 'Independent window lost the selected audio mode'
                $lblMode = $fixture.Picker.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -ceq '窗口与显示' } | Select-Object -First 1
                $cbMode = $fixture.Picker.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Count -ge 4 -and $_.Items[0] -like '*竖屏*' } | Select-Object -First 1
                $capNdMove = $fixture.Picker.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -like '*拖动画面移动*' } | Select-Object -First 1
                $lblModeWidth = [Windows.Forms.TextRenderer]::MeasureText($lblMode.Text, $lblMode.Font).Width
                Check (($lblMode.Left + $lblModeWidth) -lt $cbMode.Left) 'Fallback mode label overlapped the mode dropdown'
                Check ($capNdMove.MaximumSize.Width -gt 0) 'Fallback borderless hint lacked a maximum width'
            }
        } finally {
            foreach ($control in $fixture.Picker.Controls) {
                if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
            }
        }
    }
}
function Get-ScrcpyVersion { return $fixture.Version }
# Start with the previous release's compatibility preference, then confirm two different choices.
$settings = @{ ndMode='landscape'; ndFixed=$true; ndNoDecor=$true; ndFreeform=$true; ndAudio='off' }
foreach ($transition in @(@('兼容浮窗','原生桌面'), @('原生桌面','普通窗口'))) {
    $fixture = @{ Android=17; Version='5.2'; Starts=0; Saves=0; DialogActions=@{
        '独立窗口' = {
            param($window)
            $panel = $window.Controls | Where-Object { $_.Controls.Text -contains '应用显示方式' }
            $radios = @($panel.Controls | Where-Object { $_ -is [Windows.Forms.RadioButton] })
            Check (($radios | Where-Object Checked).Text -ceq $transition[0]) 'Last display choice was lost'
            ($radios | Where-Object Text -eq $transition[1]).PerformClick()
            & $window.AcceptButton.Action
        }
    } }
    try {
        & $click
        $native = $transition[1] -ceq '原生桌面'
        Check ($fixture.Saves -eq 1 -and !$settings.ndFreeform -and $settings.ndDesktopMode -eq $native) 'Display choice was not saved'
        Check ($settings.ndNoDecor -and ($fixture.Options -ccontains '--no-vd-system-decorations') -ne $native) 'Hidden bars preference did not resume'
        Check (($fixture.Options -ccontains '--vd-desktop-mode') -eq $native) 'Display choice did not reach scrcpy'
    } finally {
        foreach ($control in $fixture.Picker.Controls) {
            if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
        }
    }
}
foreach ($inputMode in @(
    @{ Android=17; Version='5.2'; Keyboard='uhid'; Mouse='uhid'; Expected='--keyboard=uhid|--mouse=uhid'; Desktop=$true },
    @{ Android=17; Version='5.1'; Expected='' },
    @{ Android=17; Version='5.10'; Expected=''; Desktop=$true },
    @{ Android=17; Version='5.2'; HideBars=$true; Desktop=$true; Expected='' },
    @{ Android=15; Keyboard='uhid'; Mouse='uhid'; Expected='--keyboard=uhid|--mouse=uhid' },
    @{ Android=16; Keyboard='aoa'; Mouse='uhid'; Expected='--mouse=uhid' },
    @{ Android=15; Keyboard='uhid'; Mouse=''; Expected='--keyboard=uhid' },
    @{ Android=14; Keyboard='uhid'; Mouse='uhid'; Expected='' },
    @{ Android=0; Version='5.2'; Desktop=$true; Keyboard='uhid'; Mouse='uhid'; Expected='' }
)) {
    $settings = @{
        ndMode='landscape'; ndFixed=$true; ndNoDecor=[bool]$inputMode.HideBars; ndAudio='off'; ndDesktopMode=$true
        keyboard=$inputMode.Keyboard; mouse=$inputMode.Mouse
    }
    $fixture = @{ Android=$inputMode.Android; Version=$inputMode.Version; Scans=0; Pickers=0; Starts=0; Saves=0; Picker=$null }
    try {
        & $click
        Check ($fixture.Starts -eq 1) 'Independent window did not launch with saved input settings'
        Check (($fixture.Options -ccontains '--vd-desktop-mode') -eq [bool]$inputMode.Desktop) 'Desktop mode ignored device, version or decoration constraints'
        Check ($fixture.Options -cnotcontains '--no-vd-system-decorations' -and $settings.ndNoDecor -eq [bool]$inputMode.HideBars) 'Native desktop changed the saved system bar preference'
        Check (@(Get-VideoArgs) -cnotcontains '--vd-desktop-mode') 'Desktop mode leaked into ordinary display capture'
        $actualInput = $fixture.Options -match '^--(keyboard|mouse)='
        Check (($actualInput -join '|') -ceq $inputMode.Expected) "Incorrect independent-window input options for Android $($inputMode.Android): $actualInput"
        Check ($settings.keyboard -ceq $inputMode.Keyboard -and $settings.mouse -ceq $inputMode.Mouse) 'Independent window changed the saved input modes'
    } finally {
        foreach ($control in $fixture.Picker.Controls) {
            if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
        }
    }
}
foreach ($preset in @(
    @{ Mode='portrait'; Display='1080x2340/420' },
    @{ Mode='landscape'; Display='1920x1080/240' }
)) {
    foreach ($fixed in @($false,$true)) {
        $settings = @{ ndMode=$preset.Mode; ndFixed=(-not $fixed); ndNoDecor=$false; ndBorderless=$fixed; borderless=$fixed; ndAudio='auto'; audioOn=$true }
        $fixture = @{ Scans=0; Pickers=0; Starts=0; Saves=0; Picker=$null; ToggleFixed=$true; ToggleBorderless=$true }
        try {
            & $click
            Check ($fixture.Starts -eq 1 -and $fixture.Saves -eq 1) 'Independent window preset did not launch and save'
            Check ($fixture.Options -ccontains "--new-display=$($preset.Display)") 'Independent window preset lost its dimensions or DPI'
            Check (($fixture.Options -contains '--flex-display') -eq (-not $fixed)) 'Independent window did not honor the checkbox'
            Check (-not ($fixture.Options -match '^--window-(width|height)=')) 'Independent window forced the initial desktop window size'
            Check ($settings.ndBorderless -eq (-not $fixed) -and ($fixture.Options -ccontains '--window-borderless') -eq (-not $fixed)) 'Independent window did not save or apply its own borderless setting'
            Check ($settings.borderless -eq $fixed) 'Independent window changed the global borderless setting'
            Check ($settings.ndFixed -eq $fixed) 'Independent window did not save the checkbox state'
        } finally {
            foreach ($control in $fixture.Picker.Controls) {
                if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
            }
        }
    }
}
& {
    # Simulate concurrent displays and run the real background launch logic with stub commands.
    function Wait-UiTask {
        param($Owner,$StatusText,$Inputs,$Functions,$Work)
        $Control = @{ Cancelled=$false }
        & $Work
    }
    function Invoke-ShortCommand {
        param($Path,$Arguments,$TimeoutMs,$Control)
        $reply = @{ Started=$true; ExitCode=0; Stdout='Status: ok' }
        if ($Arguments -contains '--list-displays') {
            $fixture.Queries++
            $name = ($fixture.Options -clike '--vd-name=*') -replace '^--vd-name=', ''
            $reply.Stdout = @"
    [server] List of displays:
        --display-id=0 (1080x1920, virtual, "$name")
        --display-id=6 (1080x1920, external, "$name")
        --display-id=77 (1080x1920, virtual, "Work_Display")
"@
            if ($fixture.Queries -gt 1) {
                $line = "`n    --display-id=8 (1920x1080 240dpi, virtual, `"$name`")"
                $reply.Stdout += $line
                if ($fixture.Case -eq 'duplicate') { $reply.Stdout += $line.Replace('id=8','id=9') }
                if ($fixture.Case -eq 'cancel') { $Control.Cancelled=$true }
                if ($fixture.Case -eq 'closed') { $fixture.Proc.HasExited=$true }
            }
        } elseif ($Arguments -contains 'resolve-activity') {
            Check ($Arguments -join ' ' -ceq '-s test-device shell cmd package resolve-activity --brief --components --user current -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.example.app') 'Wrong launcher lookup'
            $reply.Stdout = switch ($fixture.Case) {
                'full' { 'com.example.app/org.example.Main' }
                'missing' { 'No activity found' }
                'foreign' { 'com.other.app/.Main' }
                'invalid' { 'com.example.app/.Main;exit' }
                'ambiguous' { "com.example.app/.One`ncom.example.app/.Two" }
                'lateCancel' { $Control.Cancelled=$true; 'com.example.app/.Main' }
                default { "com.example.app/.ui.Main`r`n" }
            }
        } else {
            $fixture.Launches++
            $expected = if ($fixture.Case -eq 'full') { 'com.example.app/org.example.Main' } else { 'com.example.app/.ui.Main' }
            Check ($Arguments -join ' ' -ceq "-s test-device shell am start -W --user current --display 8 --windowingMode 5 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $expected") 'Wrong freeform launch command'
            if ($fixture.Case -eq 'rejected') { $reply.Stdout='Error: Activity not started' }
        }
        return $reply
    }
    function Stop-DevicesUi {
        param($Owner,$Items)
        Check ($Items.Count -eq 1 -and [object]::ReferenceEquals($Items[0].Proc,$fixture.Proc)) 'Wrong session stopped'
        $fixture.Stopped++
    }
    function Read-PhoneAppList {
        return @{ Apps=@{ 'com.example.app'='Test app'; 'com.example.other'='Test other' } }
    }
    foreach ($case in 'ok','full','cancel','closed','duplicate','rejected','missing','foreign','invalid','ambiguous','lateCancel') {
        $settings = @{ ndMode='landscape'; ndFreeform=$true; ndFixed=$true; ndNoDecor=$false; vdName='Work Display'; ndAudio='off' }
        $fixture = @{ Case=$case; Proc=[pscustomobject]@{HasExited=$false}; Queries=0; Launches=0; Stopped=0; Starts=0 }
        $scrcpyProcs = @(@{Proc=$fixture.Proc},@{Proc=[pscustomobject]@{HasExited=$false}})
        try {
            & $click
            Check ($fixture.Starts -eq 1 -and $fixture.Queries -eq 2) 'Freeform display was not awaited'
            Check ($fixture.Options -clike '--vd-name=Work_Display-*' -and $settings.vdName -ceq 'Work Display') 'Session name was not isolated'
            Check ($fixture.Options -ccontains '--new-display=1920x1080/240' -and !($fixture.Options -cmatch '^--(start-app|vd-desktop-mode)')) 'Native launch flags leaked into compatibility mode'
            Check ($fixture.Launches -eq [int]($case -in 'ok','full','rejected')) "Unexpected launch in $case"
            Check ($fixture.Stopped -eq [int]($case -notin 'ok','full','closed')) "Unexpected cleanup in $case"
            Check ([bool]$fixture.Heading -eq ($case -notin 'ok','full','closed','cancel','lateCancel')) "Wrong failure feedback in $case"
        } finally {
            foreach ($control in $fixture.Picker.Controls) {
                if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
            }
        }
    }
    $fixture = @{ Case='manual'; Proc=[pscustomobject]@{HasExited=$false}; Queries=0; Launches=0; Starts=0 }
    foreach ($invalid in '+?Test','+com.example.app;exit') {
        Start-FreeformWindow $form 'test-device' $invalid @() 'off' $null
        Check ($fixture.Starts -eq 0 -and $fixture.Heading -eq '无法确定要打开的应用') 'Ambiguous or invalid target opened a window'
    }
    Start-FreeformWindow $form 'test-device' '+?test a' @() 'off' $null
    Check ($fixture.Launches -eq 1) 'Unique manual app name did not resolve'
}
function Wait-UiTask {
    param($Owner, $StatusText, $Inputs, $Work)
    $Control = @{ Cancelled=$false; Process=$null }
    & $Work
}
# Exercise the real command helper with a local child so its timeout validation cannot be bypassed by the app-list mock.
$child = (Get-Process -Id $PID).Path
$command = Invoke-UiCommand $null $child @('-NoProfile','-NonInteractive','-Command', '[Console]::WriteLine("app-list-probe")') -TimeoutMs 60000
Check ($command.Started -and $command.ExitCode -eq 0 -and $command.Stdout.Trim() -ceq 'app-list-probe') 'The app list timeout was rejected before the command started'

function Invoke-UiCommand {
    param($Owner, $Exe, $Options, $StatusText, $TimeoutMs)
    Check (($Options -join '|') -eq '-s|test-device|--list-apps') 'App picker did not list apps from the selected device'
    Check ($TimeoutMs -eq 60000) 'Phone app discovery did not use its own timeout'
    $fixture.PhoneQueries++
    if ($fixture.FailedList) { return @{ Started=$true; TimedOut=$true; Error='Timed out' } }
    return @{ Started=$true; Stdout=" - Test app com.example.second`n - Another app com.example.third`n - Phone label com.example.app"; Stderr='' }
}
function Test-CommandSuccess($Result) { return ($Result.Started -and -not $Result.TimedOut) }
function Get-CommandDetail($Result) { return $Result.Error }
function Show-InputDialog { return $fixture.Inputs.Dequeue() }

$settings = @{ ndMode='settings'; ndFixed=$true; ndNoDecor=$false; ndAudio='auto'; audioOn=$true }
$fixture = @{
    Scans=0; Pickers=0; Starts=0; Saves=0
    DialogActions=@{
        '独立窗口' = {
            param($window)
            $appsCombo = @($window.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] })[0]
            Check ($appsCombo.Items.Count -eq 1) 'App actions were mixed into the app selection'
            $more = $window.Controls | Where-Object { $_.Text -ceq '更多应用' }
            & $more.Action
            Check ($appsCombo.SelectedItem.Target -ceq '+com.example.app') 'Cancel changed the selected app'
            & $more.Action
            Check ($fixture.Starts -eq 0 -and $fixture.Saves -eq 1) 'Adding a favorite launched an app or failed to save'
            Check ($appsCombo.SelectedItem.Target -ceq '+com.example.app') 'Adding a favorite changed the selected app'
            Check ($appsCombo.Items.Target -ccontains '+com.example.third') 'The newly added favorite did not appear in the app dropdown'
            & $more.Action
            Check ($fixture.Starts -eq 0 -and $fixture.Saves -eq 2) 'Selecting an app launched it or did not save the order'
            Check ($fixture.PhoneQueries -eq 1) 'Reopening More apps did not reuse the device list'
            Check (($appsCombo.Items.Target -join '|') -ceq '+com.example.third|+com.example.app|+com.example.second') 'The dropdown did not show the same favorite order as the picker'
            Check ($appsCombo.SelectedItem.Target -ceq '+com.example.second') 'Selecting an installed app lost its package'
            Check ($appsCombo.GetItemText($appsCombo.SelectedItem) -ceq 'Test app (com.example.second)') 'Same-name apps were not distinguished in the dropdown'
            & $window.AcceptButton.Action
        }
        '更多应用' = {
            param($picker)
            $fixture.Visits++
            if ($fixture.Visits -eq 1) { return }
            $search = $picker.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] }
            $favorite = $picker.Controls | Where-Object { $_.Text -cin @('加入常用','已在常用') }
            $list = $picker.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] }
            $search.Text = '['
            Check (-not $picker.AcceptButton.Enabled -and -not $favorite.Enabled) 'An unmatched search allowed selection or saving'
            $search.Text = '  pHoNe LaBeL  '
            Check ($list.Items.Count -eq 1 -and $list.SelectedItem -like 'Test app*com.example.app' -and -not $favorite.Enabled) 'Searching for the phone label did not find the single built-in row'
            if ($fixture.Visits -eq 2) {
                $search.Text = 'com.example.third'
                Check $favorite.Enabled 'A new app could not be added from More apps'
                & $favorite.Action
                Check ($picker.DialogResult -eq [Windows.Forms.DialogResult]::Cancel -and $search.Text -ceq 'com.example.third') 'Adding a favorite closed the picker or reset the search'
                Check ($favorite.Text -ceq '已在常用' -and -not $favorite.Enabled) 'A saved favorite remained actionable'
                & $favorite.Action
                Check ($fixture.Saves -eq 1 -and $fixture.Starts -eq 0) 'Adding twice wrote a duplicate or launched scrcpy'
                return
            }
            $search.Text = 'com.example.third'
            Check ($favorite.Text -ceq '已在常用' -and -not $favorite.Enabled -and $picker.AcceptButton.Enabled) 'A saved app could not still be selected on reopening'
            $search.Text = ''
            $filter = $picker.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] }
            $filter.Checked = $true
            Check ($list.Items[0] -like '*com.example.app') 'Favorites did not start in the default order'
            $data = [Windows.Forms.DataObject]::new()
            $data.SetData('ScrcpyHelper.AppFavorite', $false, 'custom:Another app')
            $point = $list.PointToScreen([Drawing.Point]::new(6, 6))
            $eventArgs = [Windows.Forms.DragEventArgs]::new($data, 0, $point.X, $point.Y, [Windows.Forms.DragDropEffects]::Move, [Windows.Forms.DragDropEffects]::None)
            $enter = $list.GetType().GetMethod('OnDragEnter', [Reflection.BindingFlags]'Instance,NonPublic')
            [void]$enter.Invoke($list, @($eventArgs))
            Check ($eventArgs.Effect -eq [Windows.Forms.DragDropEffects]::Move) 'Favorites did not accept a drag over an app row'
            $drop = $list.GetType().GetMethod('OnDragDrop', [Reflection.BindingFlags]'Instance,NonPublic')
            [void]$drop.Invoke($list, @($eventArgs))
            Check ($list.Items[0] -like '*com.example.third' -and ($script:appFavoriteOrder -join '|') -ceq 'custom:Another app|builtin:com.example.app') 'Dragging did not reorder and save favorites'
            Check ($list.SelectedItem -like '*com.example.third') 'Dragging did not keep the moved favorite selected'
            $list.SelectedIndex = 1
            $filter.Checked = $false
            Check ($list.SelectedItem -like '*com.example.app') 'Changing the filter did not keep the selected app'
            $search.Text = 'com.example.second'
            Check ($picker.AcceptButton.Enabled) 'Package-name search did not find the matching app'
            & $picker.AcceptButton.Action
        }
    }
    Visits=0; PhoneQueries=0
}
try {
    & $click
    Check ($fixture.Starts -eq 1 -and $fixture.Options -contains '--start-app=+com.example.second') 'The chosen installed app did not launch'
} finally {
    foreach ($control in $fixture.Picker.Controls) {
        if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
    }
}

$script:customApps.Clear()
$script:appFavoriteOrder.Clear()
$script:phoneAppListCache.Clear()
$script:customApps['Keys'] = 'com.example.saved'
$script:customApps['To remove'] = 'com.example.fourth'
$fixture = @{
    Scans=0; Pickers=0; Starts=0; Saves=0; FailedList=$false; BuiltInAction=''; PhoneQueries=0
    Inputs=[Collections.Queue]::new()
    DialogActions=@{
        '独立窗口' = {
            param($window)
            $appsCombo = @($window.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] })[0]
            $appsCombo.SelectedIndex = 1
            Check (-not ($window.Controls | Where-Object { $_.Text -ceq '管理常用' })) 'Independent window retained the separate favorites dialog'
            $more = $window.Controls | Where-Object { $_.Text -ceq '更多应用' }
            & $more.Action
            Check ($appsCombo.SelectedItem.Target -ceq '+com.example.saved') 'Managing favorites changed the selected app'
            Check ($appsCombo.Items.Target -cnotcontains '+com.example.fourth') 'The removed favorite stayed in the dropdown'
            $script:phoneAppListCache.Clear()
            $fixture.FailedList = $true
            & $more.Action
            Check ($fixture.PhoneQueries -eq 4) 'The app picker did not retry both fresh and cached requests'
            $fixture.FailedList = $false
            $fixture.BuiltInAction = 'remove'
            & $more.Action
            Check ($appsCombo.Items.Target -cnotcontains '+com.example.app') 'Removing a built-in app did not refresh the dropdown'
            $fixture.BuiltInAction = 'restore'
            & $more.Action
            Check ($appsCombo.Items.Target -ccontains '+com.example.app') 'Restoring a built-in app did not refresh the dropdown'
            Check ($appsCombo.SelectedItem.Target -ceq '+com.example.saved' -and $fixture.Saves -eq 7) 'Editing built-in favorites changed the selected app or did not save twice'
            $fixture.BuiltInAction = 'empty'
            & $more.Action
            Check ($appsCombo.Items.Count -eq 0 -and -not $window.AcceptButton.Enabled) 'An empty favorites list still offered to launch an app'
            $manual = $window.Controls | Where-Object { $_.Text -ceq '手动输入' }
            $fixture.Inputs.Enqueue('example')
            & $manual.Action
            Check ($appsCombo.SelectedItem.Target -ceq '+?example' -and $window.AcceptButton.Enabled) 'Manual search was not staged for launch'
            Check ($fixture.Starts -eq 0) 'An app action unexpectedly launched scrcpy'
        }
        '更多应用' = {
            param($picker)
            $filter = $picker.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] }
            $search = $picker.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] }
            $list = $picker.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] }
            $remove = $picker.Controls | Where-Object { $_.Text -ceq '移除常用' }
            $manualAdd = $picker.Controls | Where-Object { $_.Text -ceq '手动添加' }
            Check ($filter.Text -ceq '只看常用') 'More apps did not offer a favorites filter'
            if ($fixture.FailedList) {
                Check (-not $filter.Checked -and $list.Items.Count -eq 2) 'Query failure changed the default app filter or hid available apps'
                Check ($picker.Controls.Text -ccontains '读取手机应用列表超时。') 'The timeout was not reported within More apps'
                $refresh = $picker.Controls | Where-Object { $_.Text -ceq '刷新应用列表' }
                $search.Text = 'com.example.second'
                $filter.Checked = $true
                $fixture.FailedList = $false
                & $refresh.Action
                Check ($filter.Checked -and $list.Items.Count -eq 0 -and $search.Text -ceq 'com.example.second') 'Retry changed the filter or search text'
                $filter.Checked = $false
                Check ($list.Items.Count -eq 1) 'Retry did not restore matching phone apps'
                $fixture.FailedList = $true
                & $refresh.Action
                Check ($list.Items.Count -eq 1 -and $picker.Controls.Text -ccontains '读取手机应用列表超时。') 'A failed refresh discarded the last good device list'
                return
            }
            if ($fixture.BuiltInAction -eq 'empty') {
                $search.Text = 'com.example.app'
                & $remove.Action
                $search.Text = 'com.example.saved'
                & $remove.Action
                return
            }
            if ($fixture.BuiltInAction) {
                $search.Text = 'com.example.app'
                $filter.Checked = $true
                if ($fixture.BuiltInAction -eq 'remove') {
                    Check ($list.Items.Count -eq 1 -and $remove.Enabled) 'Built-in favorites were not removable'
                    & $remove.Action
                    Check ($list.Items.Count -eq 0 -and $script:hiddenBuiltInApps.ContainsKey('com.example.app')) 'Built-in favorite remained in the favorites filter'
                } else {
                    Check ($list.Items.Count -eq 0) 'Reopening resurfaced a hidden built-in favorite'
                }
                $filter.Checked = $false
                $addBack = $picker.Controls | Where-Object { $_.Text -ceq '加入常用' }
                Check ($list.Items.Count -eq 1 -and $addBack.Enabled) 'A removed built-in app was not searchable in the full list'
                if ($fixture.BuiltInAction -eq 'restore') {
                    & $addBack.Action
                    $filter.Checked = $true
                    Check ($list.Items.Count -eq 1 -and $remove.Enabled -and -not $script:hiddenBuiltInApps.ContainsKey('com.example.app')) 'Built-in favorite was not restored'
                    Check ($script:customApps.psbase.Count -eq 1) 'Restoring a built-in favorite created a duplicate custom item'
                }
                return
            }
            Check (-not $filter.Checked) 'More apps did not initially show installed apps'
            $search.Text = 'com.example.second'
            $filter.Checked = $true
            Check ($list.Items.Count -eq 0 -and -not $remove.Enabled) 'Favorites filter included an unsaved app'
            $filter.Checked = $false
            Check ($list.Items.Count -eq 1) 'Disabling the filter did not restore installed search results'
            $favorite = $picker.Controls | Where-Object { $_.Text -ceq '加入常用' }
            & $favorite.Action
            Check ($script:customApps['Test app (com.example.second)'] -ceq 'com.example.second') 'A same-name favorite overwrote or lost an app'
            $filter.Checked = $true
            Check ($list.Items.Count -eq 1 -and $remove.Enabled -and $search.Text -ceq 'com.example.second') 'The saved app did not appear under the same search in favorites'
            & $remove.Action
            Check ($list.Items.Count -eq 0 -and -not $remove.Enabled -and $fixture.Saves -eq 2) 'Removing a favorite did not refresh the list'
            $filter.Checked = $false
            Check ($list.Items.Count -eq 1 -and $picker.AcceptButton.Enabled -and $favorite.Enabled) 'Removing a favorite hid the installed app'
            $filter.Checked = $true
            $search.Text = 'com.example.app'
            Check ($list.Items.Count -eq 1 -and $remove.Enabled -and -not $favorite.Enabled) 'A built-in favorite was not recognized as removable'
            $search.Text = ''
            $fixture.Inputs.Enqueue('Keys')
            $fixture.Inputs.Enqueue('com.example.other')
            & $manualAdd.Action
            Check ($script:customApps['Keys'] -ceq 'com.example.saved' -and $fixture.Saves -eq 2) 'Manual add overwrote an existing favorite'
            $fixture.Inputs.Enqueue('Values')
            $fixture.Inputs.Enqueue('com.example.manual')
            & $manualAdd.Action
            Check ($script:customApps['Values'] -ceq 'com.example.manual' -and $remove.Enabled) 'Manual favorite was not saved and selected'
            $fixture.Inputs.Enqueue('Other name')
            $fixture.Inputs.Enqueue('com.example.saved')
            & $manualAdd.Action
            Check ($fixture.Saves -eq 3 -and $fixture.Heading -ceq '这个应用已在常用列表中') 'A favorite named Values bypassed package deduplication'
            & $remove.Action
            Check (-not $script:customApps.Contains('Values') -and $fixture.Saves -eq 4) 'Removal did not update favorites'
            Check ($list.Items.Count -gt 0 -and $list.SelectedIndex -eq -1 -and -not $remove.Enabled -and -not $picker.AcceptButton.Enabled) 'Removal selected a neighboring favorite'
            $search.Text = 'com.example.fourth'
            Check ($remove.Enabled) 'A saved app missing from the phone list could not be removed'
            & $remove.Action
            Check ($fixture.Saves -eq 5 -and $list.Items.Count -eq 0) 'Removal did not update the existing favorite'
            Check ($fixture.Starts -eq 0) 'A favorites operation launched the installed app'
        }
    }
}
try {
    & $click
    Check ($fixture.Starts -eq 0) 'Leaving the independent window launched scrcpy'
} finally {
    foreach ($control in $fixture.Picker.Controls) {
        if ($control -is [Windows.Forms.Control]) { $control.Dispose() }
    }
}
'PASS independent window regression on PowerShell ' + $PSVersionTable.PSVersion
