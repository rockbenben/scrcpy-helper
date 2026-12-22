$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join "`n") }

foreach ($varName in @(
    'cPaper','cFooterBg','cInk','cInkDark','cText2','cMuted','cRed','cRedDark','cRedBg','cRedStripBg','cRedBorder',
    'cLine','cLineStrong','cLineHover','cGreen','cGreenBg','cGreenBorder','cAmber','cAmberBg','cAmberBorder',
    'cSoft','cSoftHover','cTagBg','cWhite','cHover','cBusyInk','cBusyInkText','cBusySecBg','cBusySecText','cBusySecLine','cBusyLink',
    'defaults','performancePresets','appVersion','releaseUrl'
)) {
    $assign = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.VariablePath.UserPath -ceq $varName
    }, $true)
    if (-not $assign) { throw "Variable `$$varName not found in scrcpy-helper.ps1" }
    . ([scriptblock]::Create($assign.Extent.Text))
}

foreach ($name in @(
    'Enable-DoubleBuffer','New-RoundedPath','Draw-Glyph','Set-CardStyle','New-Lbl','New-ErrCaption','New-Caption',
    'New-Combo','New-Nud','New-Txt','New-Chk','Add-RoundedButtonPaint','New-PrimaryBtn','New-SecondaryBtn','New-LinkBtn',
    'New-SegSwitch','New-EscCancel','Get-AppFavorites','Show-Shortcuts','Show-Settings','Show-NewDisplay','Show-ScrcpyTextInput','Get-BorderlessWindowHelp',
    'Show-CustomDisplaySize','Convert-SettingsValue','Resolve-DisplayIdInput','Parse-DisplayList','Start-Scrcpy','Split-WindowsArguments','Fm-WinArg',
    'Parse-ScrcpyVersion','Get-ScrcpyVersion','Format-VersionSummary','Get-VideoEncoders','Test-CommandSuccess','Get-PerformancePresetName'
)) {
    $definition = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
    }, $true)
    if (-not $definition) { throw "Function $name not found in scrcpy-helper.ps1" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Check($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Dispose-ControlTree($Control) {
    if ($null -eq $Control) { return }
    if ($Control.PSObject.Properties['Controls'] -and $Control.Controls) {
        foreach ($child in @($Control.Controls)) { Dispose-ControlTree $child }
    }
    if ($Control -is [Windows.Forms.Control] -and -not $Control.IsDisposed) {
        $Control.Dispose()
    }
}

$script:dpiScale = 1.0
$apps = [ordered]@{ 'Test app' = 'com.example.app' }
$script:customApps = [ordered]@{}
$script:hiddenBuiltInApps = @{}
$script:appFavoriteOrder = [Collections.Generic.List[string]]::new()
$settings = [ordered]@{}
foreach ($k in $defaults.Keys) { $settings[$k] = $defaults[$k] }

$owner = [pscustomobject]@{ Font = [Drawing.Font]::new('Microsoft YaHei UI', 10) }
$fixture = @{ OnShowDialog = $null; OnShow = $null; Dialog = $null; ResizableSupported = $true }
function Test-ResizableBorderlessSupported { return $fixture.ResizableSupported }

if (-not ('Native.Win' -as [type])) {
    Add-Type -Namespace Native -Name Win -MemberDefinition @'
public static bool TestTopmost = false;
public static System.IntPtr TestForeground = System.IntPtr.Zero;
public static int[] TestBounds = new int[] { 100, 120, 500, 720 };
public static int ActivateCount = 0;
public static uint TrackedInputProcess = 0;
public static void TrackTextInput(uint process) { TrackedInputProcess = process; }
public static System.IntPtr LastActivateTarget = System.IntPtr.Zero;
public static System.IntPtr LastActivatePrevious = System.IntPtr.Zero;
public static bool IsTopmost(System.IntPtr window) { return TestTopmost; }
public static int[] GetWindowBounds(System.IntPtr window) { return TestBounds; }
public static System.IntPtr GetForegroundWindow() { return TestForeground; }
public static bool ActivateInputWindow(System.IntPtr target, System.IntPtr previous) {
    ActivateCount++;
    LastActivateTarget = target;
    LastActivatePrevious = previous;
    return true;
}
'@
}

function New-Dialog($Title, $W, $H, $Owner) {
    $dialog = [pscustomobject]@{
        Title=$Title; ClientSize=[Drawing.Size]::new($W, $H); Width=$W; Height=$H
        Location=[Drawing.Point]::new(0, 0); TopMost=$false; StartPosition='CenterParent'
        Handle=[IntPtr]900; Font=$Owner.Font; BackColor=$cPaper; Tag=$null
        AcceptButton=$null; CancelButton=$null; DialogResult=[Windows.Forms.DialogResult]::Cancel
        Controls=[Collections.ArrayList]::new()
        IsDisposed=$false; WindowState=[Windows.Forms.FormWindowState]::Normal; KeyPreview=$false
        _LoadHandlers=[Collections.ArrayList]::new()
        _ShownHandlers=[Collections.ArrayList]::new()
        _ClosingHandlers=[Collections.ArrayList]::new()
        _ClosedHandlers=[Collections.ArrayList]::new()
        _KeyDownHandlers=[Collections.ArrayList]::new()
        _ShowCalls=0; _ActivateCalls=0
        _Closed=$false
    }
    $dialog | Add-Member ScriptMethod Add_Load { param($h) [void]$this._LoadHandlers.Add($h) }
    $dialog | Add-Member ScriptMethod Add_Shown { param($h) [void]$this._ShownHandlers.Add($h) }
    $dialog | Add-Member ScriptMethod Add_FormClosing { param($h) [void]$this._ClosingHandlers.Add($h) }
    $dialog | Add-Member ScriptMethod Add_FormClosed { param($h) [void]$this._ClosedHandlers.Add($h) }
    $dialog | Add-Member ScriptMethod Add_KeyDown { param($h) [void]$this._KeyDownHandlers.Add($h) }
    $dialog | Add-Member ScriptMethod Activate { $this._ActivateCalls++ }
    $dialog | Add-Member ScriptMethod Dispose { $this.IsDisposed = $true }
    $dialog | Add-Member ScriptMethod Show {
        param($Parent)
        $this._ShowCalls++
        foreach ($h in $this._LoadHandlers) { & $h $this ([EventArgs]::Empty) }
        foreach ($h in $this._ShownHandlers) { & $h $this ([EventArgs]::Empty) }
        if ($fixture.OnShow) { & $fixture.OnShow $this }
    }
    $dialog | Add-Member ScriptMethod ShowDialog {
        param($Parent)
        foreach ($h in $this._LoadHandlers) { & $h $this ([EventArgs]::Empty) }
        foreach ($h in $this._ShownHandlers) { & $h $this ([EventArgs]::Empty) }
        if ($fixture.OnShowDialog) { & $fixture.OnShowDialog $this }
        $this.Close()
        return $this.DialogResult
    }
    $dialog | Add-Member ScriptMethod Close {
        if ($this._Closed) { return }
        $this._Closed = $true
        foreach ($h in $this._ClosingHandlers) { & $h $this ([EventArgs]::Empty) }
        foreach ($h in $this._ClosedHandlers) { & $h $this ([EventArgs]::Empty) }
        $this.IsDisposed = $true
    }
    $fixture.Dialog = $dialog
    return $dialog
}

try {
    # 0. Version constants, release link target, scrcpy version parsing and caching
    Check ($appVersion -ceq 'dev') "Unexpected source appVersion: '$appVersion' (expected 'dev')"
    Check ($releaseUrl -ceq 'https://github.com/rockbenben/scrcpy-helper/releases/latest') "Unexpected releaseUrl: '$releaseUrl'"
    $ghClick = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
        $node.Expression.Extent.Text -eq '$btnGh' -and $node.Member.Value -eq 'Add_Click'
    }, $true)
    Check ($null -ne $ghClick -and $ghClick.Arguments[0].Extent.Text -like '*Start-Process $releaseUrl*') 'Main window GitHub icon did not target $releaseUrl'

    Check ((Parse-ScrcpyVersion "scrcpy 5.1 <https://github.com/Genymobile/scrcpy>`r`nDependencies:") -ceq '5.1') 'Failed to parse standard scrcpy 5.1 version'
    Check ((Parse-ScrcpyVersion "WARN: something`n  scrcpy v3.3.1  `n") -ceq '3.3.1') 'Failed to parse 3-part scrcpy version after warning line'
    Check ((Parse-ScrcpyVersion '') -ceq '' -and (Parse-ScrcpyVersion 'adb 1.0.41') -ceq '') 'Unexpected version parsed from invalid output'
    Check ((Format-VersionSummary 'dev' '5.1') -ceq '助手 开发版 · scrcpy 5.1') 'Dev version summary with scrcpy was wrong'
    Check ((Format-VersionSummary 'dev' '') -ceq '助手 开发版') 'Dev version summary without scrcpy was wrong'
    Check ((Format-VersionSummary '1.7.7' '5.1') -ceq '助手 v1.7.7 · scrcpy 5.1') 'Release version summary with scrcpy was wrong'
    Check ((Format-VersionSummary '1.7.7' '') -ceq '助手 v1.7.7') 'Release version summary without scrcpy was wrong'

    # Release workflow injection smoke test: regex matches source and keeps UTF-8 BOM + valid syntax
    $stagedSmoke = Join-Path ([IO.Path]::GetTempPath()) ('scrcpy-inject-' + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        Copy-Item -LiteralPath (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1') -Destination $stagedSmoke -Force
        $utf8Bom = [Text.UTF8Encoding]::new($true)
        $srcText = [IO.File]::ReadAllText($stagedSmoke, $utf8Bom)
        $verRx = [regex]'(?m)^\$appVersion\s*=\s*''dev''\r?$'
        Check ($verRx.IsMatch($srcText)) 'Release injection regex did not match source scrcpy-helper.ps1'
        $injectedText = $verRx.Replace($srcText, { param($m) $m.Value.Replace("'dev'", "'1.7.7'") }, 1)
        [IO.File]::WriteAllText($stagedSmoke, $injectedText, $utf8Bom)
        $smokeBytes = [IO.File]::ReadAllBytes($stagedSmoke)
        Check ($smokeBytes.Length -ge 3 -and $smokeBytes[0] -eq 0xEF -and $smokeBytes[1] -eq 0xBB -and $smokeBytes[2] -eq 0xBF) 'Injected script lost UTF-8 BOM'
        $smokeTok = $null; $smokeErr = $null
        $smokeAst = [Management.Automation.Language.Parser]::ParseFile($stagedSmoke, [ref]$smokeTok, [ref]$smokeErr)
        Check ($smokeErr.Count -eq 0) "Injected script failed parse: $($smokeErr[0].Message)"
        $injectedVerAssign = $smokeAst.Find({ param($node)
            $node -is [Management.Automation.Language.AssignmentStatementAst] -and
            $node.Left.VariablePath.UserPath -ceq 'appVersion'
        }, $true)
        Check ($null -ne $injectedVerAssign -and $injectedVerAssign.Right.Extent.Text -ceq "'1.7.7'") 'Injected script did not set $appVersion to 1.7.7'
    } finally {
        if (Test-Path -LiteralPath $stagedSmoke) { Remove-Item -LiteralPath $stagedSmoke -Force -ErrorAction SilentlyContinue }
    }

    & {
        $probeState = @{ Calls = 0; Result = [pscustomobject]@{ Started=$true; TimedOut=$false; ExitCode=0; Stdout='scrcpy 5.1'; Stderr='' } }
        function Invoke-ShortCommand { param($FilePath, $ArgumentList, $TimeoutMs) $probeState.Calls++; return $probeState.Result }
        $tmpExe = Join-Path ([IO.Path]::GetTempPath()) ('scrcpy-ver-' + [guid]::NewGuid().ToString('N') + '.exe')
        $script:scrcpyVersionCache = @{ Path = ''; Stamp = ''; Version = '' }
        try {
            [IO.File]::WriteAllText($tmpExe, 'stub-1')
            Check ((Get-ScrcpyVersion $tmpExe) -ceq '5.1' -and $probeState.Calls -eq 1) 'Get-ScrcpyVersion did not parse initial version'
            Check ((Get-ScrcpyVersion $tmpExe) -ceq '5.1' -and $probeState.Calls -eq 1) 'Get-ScrcpyVersion did not reuse cached version'
            [IO.File]::WriteAllText($tmpExe, 'stub-2-modified')
            $probeState.Result = [pscustomobject]@{ Started=$true; TimedOut=$false; ExitCode=0; Stdout='scrcpy 5.2'; Stderr='' }
            Check ((Get-ScrcpyVersion $tmpExe) -ceq '5.2' -and $probeState.Calls -eq 2) 'Get-ScrcpyVersion did not invalidate cache when file changed'
            [IO.File]::WriteAllText($tmpExe, 'stub-3-fail')
            $probeState.Result = [pscustomobject]@{ Started=$true; TimedOut=$false; ExitCode=1; Stdout=''; Stderr='boom' }
            Check ((Get-ScrcpyVersion $tmpExe) -ceq '' -and $probeState.Calls -eq 3) 'Failed Get-ScrcpyVersion did not return empty string'
            $probeState.Result = [pscustomobject]@{ Started=$true; TimedOut=$false; ExitCode=0; Stdout='scrcpy 5.3'; Stderr='' }
            Check ((Get-ScrcpyVersion $tmpExe) -ceq '5.3' -and $probeState.Calls -eq 4) 'Failed Get-ScrcpyVersion poisoned cache'
        } finally {
            $script:scrcpyVersionCache = @{ Path = ''; Stamp = ''; Version = '' }
            if (Test-Path -LiteralPath $tmpExe) { Remove-Item -LiteralPath $tmpExe -Force -ErrorAction SilentlyContinue }
        }
    }

    # 1. Show-Shortcuts: modeless singleton, two-column zero-scroll layout, adaptive keycaps, and Esc close
    $shortcutsClick = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
        $node.Expression.Extent.Text -eq '$btnShortcuts' -and $node.Member.Value -eq 'Add_Click'
    }, $true)
    Check ($null -ne $shortcutsClick -and $shortcutsClick.Arguments[0].Extent.Text -notlike '*Invoke-MainFlow*') 'Shortcuts button click must not acquire Invoke-MainFlow busy lock'
    $busyLinksAssign = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$script:busyLinks'
    }, $true)
    Check ($null -ne $busyLinksAssign -and $busyLinksAssign.Right.Extent.Text -notlike '*$btnShortcuts*') 'busyLinks must not dim shortcuts button'

    $script:shortcutsDialogState = @{ Dialog = $null }
    $fixture.OnShowDialog = { param($dlg) throw 'Show-Shortcuts must open modelessly via Show(), not ShowDialog()' }
    $fixture.OnShow = {
        param($dlg)
        Check ($dlg._ShowCalls -eq 1) 'Shortcuts dialog did not invoke Show()'
        Check ($dlg.KeyPreview) 'Shortcuts dialog must enable KeyPreview for Esc close'
        $scroll = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.AutoScroll } | Select-Object -First 1
        Check ($null -eq $scroll) 'Shortcuts dialog must not use an AutoScroll container'
        $closeBtn = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '知道了' } | Select-Object -First 1
        Check ($null -eq $closeBtn) 'Shortcuts dialog must remove the full-width bottom button'

        $tipPanel = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Top -eq 12 } | Select-Object -First 1
        Check ($null -ne $tipPanel) 'Shortcuts tip panel missing'
        $escHint = $tipPanel.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -ceq '按 Esc 关闭' } | Select-Object -First 1
        Check ($null -ne $escHint) 'Shortcuts Esc hint missing'

        $cards = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Top -ge 52 })
        Check ($cards.Count -eq 4) "Expected 4 shortcuts cards, got $($cards.Count)"
        $colXs = @($cards | ForEach-Object { $_.Left } | Select-Object -Unique | Sort-Object)
        Check ($colXs.Count -eq 2) "Expected 2 columns of shortcuts cards, got $($colXs.Count)"
        foreach ($card in $cards) {
            Check ($card.Bottom -le ($dlg.ClientSize.Height - 10)) "Shortcuts card bottom ($($card.Bottom)) exceeded dialog height $($dlg.ClientSize.Height)"
            Check ($card.Right -le ($dlg.ClientSize.Width - 16)) "Shortcuts card right ($($card.Right)) exceeded dialog width $($dlg.ClientSize.Width)"
        }
        for ($a = 0; $a -lt $cards.Count; $a++) {
            for ($b = $a + 1; $b -lt $cards.Count; $b++) {
                Check (-not $cards[$a].Bounds.IntersectsWith($cards[$b].Bounds)) "Shortcuts cards $a and $b overlapped"
            }
        }

        $foundExitRow = $false
        $foundQuickInputRow = $false
        $foundMoveRow = $false
        $kbdWidths = @{}
        $expectedKeys = @{
            '通知栏 展开 / 收起' = 'Alt + N / Shift + N'
            '暂停 / 恢复画面' = 'Alt + Z / Shift + Z'
            '摄像头补光灯 开 / 关' = 'Alt + T / Shift + T'
            '锁屏点亮 / 息屏继续投' = 'Alt + P / Alt + O'
            '实体键盘 · 键盘设置' = 'Alt + K'
        }
        $foundKeyboardSettingsRow = $false
        foreach ($card in $cards) {
            $acts = @($card.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Left -eq 12 -and -not $_.AutoSize })
            $kbds = @($card.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Left -gt 100 })
            Check ($acts.Count -gt 0 -and $acts.Count -eq $kbds.Count) 'Shortcuts card row count mismatch'
            for ($i = 0; $i -lt $acts.Count; $i++) {
                $act = $acts[$i]
                $kbd = $kbds[$i]
                $kbdWidths[$kbd.Text] = $kbd.Width
                if ($act.Text -ceq '退出投屏窗口') {
                    $foundExitRow = $true
                    Check ($kbd.Text -ceq '左 Alt + Q') "Expected '左 Alt + Q' for exit shortcut, got '$($kbd.Text)'"
                }
                if ($act.Text -ceq '快捷输入中文') {
                    $foundQuickInputRow = $true
                    Check ($kbd.Text -ceq 'Ctrl + Shift + F8') "Expected 'Ctrl + Shift + F8' for quick input shortcut, got '$($kbd.Text)'"
                }
                if ($act.Text -ceq '移动无边框窗口') {
                    $foundMoveRow = $true
                    Check ($kbd.Text -ceq '左 Alt + 左键拖动') 'Borderless drag shortcut was incorrect'
                }
                if ($act.Text -ceq '实体键盘 · 键盘设置') {
                    $foundKeyboardSettingsRow = $true
                }
                if ($expectedKeys.ContainsKey($act.Text)) {
                    Check ($kbd.Text -ceq $expectedKeys[$act.Text]) "Shortcut '$($act.Text)' expected '$($expectedKeys[$act.Text])', got '$($kbd.Text)'"
                }
                Check ($act.Right -lt $kbd.Left) "Shortcut action overlapped keycap on '$($act.Text)'"
                $actW = [Windows.Forms.TextRenderer]::MeasureText($act.Text, $act.Font).Width
                $kbdW = [Windows.Forms.TextRenderer]::MeasureText($kbd.Text, $kbd.Font).Width
                Check (($act.Width - $actW) -ge 8) "Shortcut action '$($act.Text)' width $($act.Width) too tight for text $actW"
                Check (($kbd.Width - $kbdW) -ge 12) "Shortcut keycap '$($kbd.Text)' width $($kbd.Width) too tight for text $kbdW"
            }
        }
        Check ($kbdWidths['Alt + I'] -lt ($kbdWidths['Shift + 中键 / 右键'] - 40)) "Keycaps did not adapt to text width (Alt + I=$($kbdWidths['Alt + I']), Shift + 中键 / 右键=$($kbdWidths['Shift + 中键 / 右键']))"
        Check $foundExitRow 'Exit shortcut row was not found in Show-Shortcuts'
        Check $foundQuickInputRow 'Quick input shortcut row was not found in Show-Shortcuts'
        Check $foundKeyboardSettingsRow 'Keyboard settings shortcut row was not found in Show-Shortcuts'
        Check ($foundMoveRow -eq $fixture.ResizableSupported) 'Shortcuts advertised the wrong borderless capabilities'
        if ($fixture.ResizableSupported) {
            $colBottoms = @($colXs | ForEach-Object { $cx = $_; ($cards | Where-Object { $_.Left -eq $cx } | Measure-Object -Property Bottom -Maximum).Maximum })
            Check ($colBottoms[0] -eq $colBottoms[1]) "Shortcuts columns bottom did not align: $($colBottoms -join ' vs ')"
        }
    }
    foreach ($supported in @($true, $false)) {
        $fixture.ResizableSupported = $supported
        $dlg1 = Show-Shortcuts $owner
        try {
            $dlg2 = Show-Shortcuts $owner
            Check ([object]::ReferenceEquals($dlg1, $dlg2)) 'Show-Shortcuts did not reuse open singleton dialog'
            Check ($dlg1._ActivateCalls -eq 1 -and $dlg1._ShowCalls -eq 1) 'Reopening shortcuts dialog should activate without re-showing'

            $escEvent = [Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Escape)
            foreach ($h in $dlg1._KeyDownHandlers) { & $h $dlg1 $escEvent }
            Check ($dlg1.IsDisposed -and $null -eq $script:shortcutsDialogState.Dialog) 'Escape key did not close shortcuts dialog and clear singleton state'
            Check ($escEvent.Handled -and $escEvent.SuppressKeyPress) 'Escape key handler did not mark event handled'

            $dlg3 = Show-Shortcuts $owner
            Check (-not [object]::ReferenceEquals($dlg1, $dlg3)) 'Reopening shortcuts after Esc close did not create a fresh dialog'
            $dlg3.Close()
            Dispose-ControlTree $dlg3
        } finally {
            Dispose-ControlTree $dlg1
            $script:shortcutsDialogState.Dialog = $null
        }
    }
    $fixture.OnShow = $null

    # 2. Show-Settings: control tab clearance + symmetric preset & noControl linkage
    $fixture.OnShowDialog = {
        param($dlg)
        Check ($dlg.ClientSize.Height -ge 428) 'Settings dialog height was not expanded for control tab spacing'
        $bottomButtons = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -cin @('保存','取消','恢复默认') })
        Check ($bottomButtons.Count -eq 3) 'Settings bottom buttons missing'
        foreach ($btn in $bottomButtons) {
            Check ($btn.Bottom -le ($dlg.ClientSize.Height - 10)) "Settings button '$($btn.Text)' bottom margin too small"
        }
        $btnReset = $bottomButtons | Where-Object { $_.Text -ceq '恢复默认' } | Select-Object -First 1
        $btnSave = $bottomButtons | Where-Object { $_.Text -ceq '保存' } | Select-Object -First 1
        $expectedVerText = Format-VersionSummary $fixture.AppVersion $fixture.ScrcpyVersion
        $lblVer = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -ceq $expectedVerText } | Select-Object -First 1
        Check ($null -ne $lblVer) "Settings bottom version label missing or mismatched (expected '$expectedVerText')"
        Check ($lblVer.Left -gt $btnReset.Right -and $lblVer.Right -lt $btnSave.Left) 'Settings version label overlapped bottom buttons'
        Check ($lblVer.Bottom -le ($dlg.ClientSize.Height - 10)) 'Settings version label bottom margin too small'

        $nav = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] } | Select-Object -First 1
        $panels = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Width -gt 400 })
        Check ($panels.Count -eq 8 -and ($nav.Items -join ',') -eq '常用,画质,播放,屏幕与窗口,控制,独立窗口,录制,通用') 'Unexpected settings categories'

        Check (@($panels.Controls | Where-Object Text -eq '把手机声音也传到电脑').Count -eq 1) 'Duplicate audio toggle'
        $tabPlayback = $panels[$nav.Items.IndexOf('播放')]
        $chkAudio = $tabPlayback.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -eq '把手机声音也传到电脑' } | Select-Object -First 1
        $audioCombos = @($tabPlayback.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and ($_.Items.Contains('手机麦克风') -or $_.Items.Contains('AAC（兼容）')) })
        Check ($audioCombos.Count -eq 2) 'Playback audio combos were missing'
        Check ($audioCombos[0].Enabled -eq $chkAudio.Checked -and $audioCombos[1].Enabled -eq $chkAudio.Checked) 'Audio combos initial enabled state did not match checkbox'
        $chkAudio.Checked = $false
        Check (-not $audioCombos[0].Enabled -and -not $audioCombos[1].Enabled) 'Unchecking audio did not disable audio combos'
        $chkAudio.Checked = $true
        Check ($audioCombos[0].Enabled -and $audioCombos[1].Enabled) 'Re-checking audio did not re-enable audio combos'
        foreach ($category in @('屏幕与窗口','独立窗口')) {
            $borderlessHelp = $panels[$nav.Items.IndexOf($category)].Controls | Where-Object {
                $_ -is [Windows.Forms.Label] -and $_.Text -match '拖动画面移动|当前环境仅隐藏标题栏'
            } | Select-Object -First 1
            $expected = if ($fixture.ResizableSupported) { '*拖动画面移动*' } else { '*当前环境仅隐藏标题栏' }
            Check ($null -ne $borderlessHelp -and $borderlessHelp.Text -like $expected) 'Settings showed the wrong borderless hint'
        }
        $nav.SelectedItem = '控制'
        $tabCtrl = $panels[$nav.SelectedIndex]
        Check $tabCtrl.Visible 'Selecting the control nav item did not show the control tab'
        foreach ($ctrl in $tabCtrl.Controls) {
            Check ($ctrl.Right -le $tabCtrl.Width) "Control tab item '$($ctrl.Text)' exceeded panel width"
            Check ($ctrl.Bottom -le ($tabCtrl.Height - 6)) "Control tab item '$($ctrl.Text)' clipped near panel bottom ($($ctrl.Bottom)/$($tabCtrl.Height))"
        }
        foreach ($panelIndex in @('播放','屏幕与窗口','独立窗口')) {
            $panel = $panels[$nav.Items.IndexOf($panelIndex)]
            foreach ($ctrl in $panel.Controls) {
                Check ($ctrl.Right -le $panel.Width) "Settings panel $panelIndex item '$($ctrl.Text)' exceeded panel width"
                Check ($ctrl.Bottom -le ($panel.Height - 6)) "Settings panel $panelIndex item '$($ctrl.Text)' clipped near panel bottom ($($ctrl.Bottom)/$($panel.Height))"
            }
        }

        $combos = @($tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] } | Sort-Object Top)
        $cbKb = $combos[0]
        $cbMouse = $combos[1]
        $capKbCn = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Top -eq 44 } | Select-Object -First 1
        Check ($null -ne $capKbCn -and $capKbCn.Text -like '*Ctrl+Shift+F8*') 'Keyboard mode caption did not mention Ctrl+Shift+F8'
        Check ($capKbCn.Bottom -lt $cbMouse.Top) "Keyboard mode caption ($($capKbCn.Bottom)) overlapped mouse combo ($($cbMouse.Top))"
        Check ((Get-Command Show-Settings).Definition.Contains('`nAndroid 15 及以上的独立窗口')) 'Control preset tooltip was not broken into multiple lines'
        $chkNoCtrl = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -like '只投屏*' } | Select-Object -First 1
        $chkPowerOff = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -like '结束投屏*' } | Select-Object -First 1
        $chkTouches = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -ceq '显示触摸点' } | Select-Object -First 1
        $chkGamepad = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -like '启用手柄*' } | Select-Object -First 1
        $btnPreset = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -cin @('改用实体键鼠','改用默认键鼠') } | Select-Object -First 1
        $capPreset = $tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Top -eq 268 } | Select-Object -First 1

        Check ($null -ne $capPreset -and $capPreset.MaximumSize.Width -gt 0) 'Control preset caption lacked MaximumSize'
        Check ($btnPreset.Text -ceq '改用实体键鼠') 'Initial control preset button text was unexpected'
        $capPresetW = [Windows.Forms.TextRenderer]::MeasureText($capPreset.Text, $capPreset.Font).Width
        Check (($capPreset.Left + $capPresetW) -lt $btnPreset.Left) 'Control preset caption overlapped preset button'

        $chkNoCtrl.Checked = $true
        foreach ($c in @($cbKb, $cbMouse, $chkPowerOff, $chkTouches, $chkGamepad)) {
            Check (-not $c.Enabled) "Control '$($c.Text)' stayed enabled when noControl was checked"
        }
        Check $btnPreset.Enabled 'Preset button became disabled under noControl'

        $btnPreset.PerformClick()
        Check ($cbKb.Vals[$cbKb.SelectedIndex] -ceq 'uhid' -and $cbMouse.Vals[$cbMouse.SelectedIndex] -ceq 'uhid') 'UHID preset did not update both combos'
        Check (-not $chkNoCtrl.Checked) 'UHID preset did not clear noControl'
        Check ($btnPreset.Text -ceq '改用默认键鼠') 'Preset button did not flip to default preset'
        foreach ($c in @($cbKb, $cbMouse, $chkPowerOff, $chkTouches, $chkGamepad)) {
            Check $c.Enabled "Control '$($c.Text)' did not re-enable after clearing noControl"
        }

        $chkNoCtrl.Checked = $true
        $btnPreset.PerformClick()
        Check ($cbKb.Vals[$cbKb.SelectedIndex] -ceq '' -and $cbMouse.Vals[$cbMouse.SelectedIndex] -ceq '') 'Default preset did not reset both combos'
        Check (-not $chkNoCtrl.Checked) 'Default preset did not clear noControl'
        Check ($btnPreset.Text -ceq '改用实体键鼠') 'Preset button did not flip back to UHID preset'
        foreach ($c in @($cbKb, $cbMouse, $chkPowerOff, $chkTouches, $chkGamepad)) {
            Check $c.Enabled "Control '$($c.Text)' did not re-enable after applying default preset"
        }
    }
    foreach ($case in @(
        @{ Supported = $true;  AppVer = 'dev';   ScrcpyVer = '5.1' },
        @{ Supported = $false; AppVer = 'dev';   ScrcpyVer = '' },
        @{ Supported = $true;  AppVer = '1.7.7'; ScrcpyVer = '5.1' }
    )) {
        $fixture.ResizableSupported = $case.Supported
        $fixture.AppVersion = $case.AppVer
        $fixture.ScrcpyVersion = $case.ScrcpyVer
        & {
            $appVersion = $case.AppVer
            function Get-ScrcpyVersion { return $fixture.ScrcpyVersion }
            try {
                [void](Show-Settings $owner)
            } finally {
                Dispose-ControlTree $fixture.Dialog
            }
        }
    }

    # 2b. Show-Settings 5.1 display query (success, failure, empty, dropdown clamping) and vdName save roundtrip
    $fixture.QueryMode = 'ok'
    $fixture.LastResultHeading = $null
    function script:Save-Settings { $fixture.SettingsSaved++ }
    function script:Resolve-Tools {}
    function script:Show-ResultDialog {
        param($Owner, $Title, $Heading, $Body, $Detail)
        $fixture.LastResultHeading = $Heading
        return 'ok'
    }
    function script:Wait-DeviceScan { param($Owner) return @{ Success=$true; Cancelled=$false; Devices=@('usb-1'); Error='' } }
    function script:Resolve-Target { param($Owner, [string[]]$Devices) return @{ Ok=$true; Serial=$Devices[0]; Reason='' } }
    function script:Get-DeviceDisplays {
        param([string]$Serial, $Owner)
        if ($fixture.QueryMode -eq 'error') {
            return @{ Ok=$false; Cancelled=$false; Listed=$false; Displays=@(); Detail='adb failed' }
        }
        if ($fixture.QueryMode -eq 'empty') {
            return @{ Ok=$true; Cancelled=$false; Listed=$true; Displays=@(); Detail='' }
        }
        return @{
            Ok=$true; Cancelled=$false; Listed=$true; Detail=''
            Displays=@(
                [pscustomobject]@{ Id='0'; Label='0 · 1080x2340 420dpi · 内置 · Built-in Screen' }
                [pscustomobject]@{ Id='2'; Label=('2 · 1920x1080 160dpi · 虚拟 · ' + ('VeryLongDisplayName-' * 12)) }
            )
        }
    }
    $fixture.SettingsSaved = 0
    $settings.ndDesktopMode = $true
    $settings.ndSize = '1440x900'
    $settings.ndDpi = '280'
    $fixture.OnShowDialog = {
        param($dlg)
        $nav = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] } | Select-Object -First 1
        $nav.SelectedItem = '屏幕与窗口'
        $panels = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Width -gt 400 })
        $btnQuery = $panels[$nav.SelectedIndex].Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '查询' } | Select-Object -First 1
        $cbDisp = $panels[$nav.SelectedIndex].Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.DropDownStyle -eq 'DropDown' } | Select-Object -First 1
        $txtVd = $panels[$nav.Items.IndexOf('独立窗口')].Controls | Where-Object { $_ -is [Windows.Forms.TextBox] } | Select-Object -First 1
        $btnSave = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '保存' } | Select-Object -First 1
        Check ($null -ne $btnQuery -and $null -ne $cbDisp -and $null -ne $txtVd -and $null -ne $btnSave) '5.1 settings controls missing'
        $fixture.QueryMode = 'error'
        $btnQuery.PerformClick()
        Check ($fixture.LastResultHeading -ceq '无法读取手机屏幕列表') 'Display query error did not show result dialog'
        $fixture.QueryMode = 'empty'
        $btnQuery.PerformClick()
        Check ($fixture.LastResultHeading -ceq '没有读取到可用屏幕') 'Empty display list did not show result dialog'
        $fixture.QueryMode = 'ok'
        $btnQuery.PerformClick()
        Check ($cbDisp.Items.Count -eq 3 -and $cbDisp.Items[2] -like '2 · 1920x1080 160dpi · 虚拟 · VeryLongDisplayName-*') 'Display query did not populate combo items'
        $onDropDown = $cbDisp.GetType().GetMethod('OnDropDown', [Reflection.BindingFlags]'Instance,NonPublic')
        [void]$onDropDown.Invoke($cbDisp, @([EventArgs]::Empty))
        Check ($cbDisp.DropDownWidth -gt $cbDisp.Width -and $cbDisp.DropDownWidth -le 520) "Display DropDownWidth ($($cbDisp.DropDownWidth)) was not clamped cleanly"
        $prevDpiScale = $script:dpiScale
        $script:dpiScale = 1.5
        try {
            [void]$onDropDown.Invoke($cbDisp, @([EventArgs]::Empty))
            Check ($cbDisp.DropDownWidth -gt 520 -and $cbDisp.DropDownWidth -le 780) "Display DropDownWidth ($($cbDisp.DropDownWidth)) did not scale with dpiScale=1.5"
        } finally {
            $script:dpiScale = $prevDpiScale
        }
        $cbDisp.SelectedIndex = 2
        $nav.SelectedItem = '独立窗口'
        $nd = $panels[$nav.SelectedIndex]
        Check (!($nd.Controls.Text -match '^(桌面模式|兼容浮窗模式)')) 'Duplicate mode choices in settings'
        foreach ($hint in @('*跟随「设置」里的尺寸*横竖屏预设*', '*自定义*同步更新*', '*原生桌面由系统管理*', '*三种显示方式通用*', '*普通投屏、录屏和独立窗口*')) {
            Check ([bool]($nd.Controls.Text -like $hint)) "Missing independent window scope hint: $hint"
        }
        $picture = @($nd.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] } | Sort-Object Top)
        Check ($picture[0].Text -ceq '1440x900' -and $picture[1].Text -ceq '自定义 280') 'Custom screen settings were not restored'
        $hideBars = $nd.Controls | Where-Object { $_.Text -ceq '隐藏手机状态栏和导航栏' }
        $hideBars.Checked = $true
        $txtVd.Text = '  WorkDisplay  '
        $btnSave.PerformClick()
    }
    try {
        [void](Show-Settings $owner)
    } finally {
        Dispose-ControlTree $fixture.Dialog
        $fixture.OnShowDialog = $null
    }
    Check ($fixture.SettingsSaved -eq 1 -and $settings.displayId -ceq '2' -and $settings.vdName -ceq 'WorkDisplay') '5.1 settings did not save displayId or vdName'
    Check ($settings.ndDesktopMode -and !$settings.ndFreeform -and $settings.ndNoDecor) 'Global settings changed independent display mode'
    Check ($settings.ndSize -ceq '1440x900' -and $settings.ndDpi -ceq '280') 'Saving changed custom size or DPI'
    $settings.ndSize = $defaults.ndSize
    $settings.ndDpi = $defaults.ndDpi
    $settings.ndNoDecor = $defaults.ndNoDecor
    $settings.ndDesktopMode = $defaults.ndDesktopMode
    $settings.displayId = $defaults.displayId
    $settings.vdName = $defaults.vdName

    & {
        $settings = @{}
        foreach ($key in $defaults.Keys) { $settings[$key] = $defaults[$key] }
        function Invoke-UiCommand {
            param($Owner, $FilePath, $ArgumentList, $StatusText)
            Check (($ArgumentList -join ' ') -eq '-s usb-1 --list-encoders') 'Queried wrong device or option'
            return @{ Started=$true; ExitCode=0; Stdout=@'
--video-codec=h264 --video-encoder=c2.fast (hw)
--video-codec=h265 --video-encoder=c2.soft (sw)
'@ }
        }
        $fixture.OnShowDialog = {
            param($dlg)
            $nav = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] }
            $tabs = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Width -gt 400 })
            $common = $tabs[0]
            ($common.Controls | Where-Object Text -eq '性能预设').PerformClick()
            Check ($nav.SelectedItem -eq '画质') 'Performance shortcut failed'
            $perf = $tabs[$nav.SelectedIndex]
            Check $perf.Visible 'Performance panel hidden'
            $videoFields = @($perf.Controls | Where-Object { $_ -is [Windows.Forms.NumericUpDown] } | Sort-Object Top)
            Check ($videoFields.Count -eq 3) 'Missing size, fps or bit rate in performance panel'
            foreach ($profile in @(@('高清',1920,60,12), @('流畅',1280,60,4))) {
                ($perf.Controls | Where-Object Text -eq $profile[0]).PerformClick()
                $summary = "$($profile[1]) px  ·  $($profile[2]) 帧/秒  ·  $($profile[3]) Mbps  ·  H.264"
                Check ($common.Controls.Text -contains $summary) "Wrong preset summary for $($profile[0])"
            }
            ($perf.Controls | Where-Object Text -eq '均衡').PerformClick()
            Check (($videoFields.Value -join ',') -eq '1496,60,0') 'Balanced preset did not restore default video settings'
            $codec = $perf.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Contains('H.265') }
            $encoder = $perf.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Contains('自动') }
            $codec.SelectedIndex = 1
            ($perf.Controls | Where-Object Text -eq '查询').PerformClick()
            $encoder.DroppedDown = $false
            Check ($encoder.Items.Count -eq 2 -and $encoder.Items[1] -eq 'c2.soft (软件)') 'Wrong H.265 choices'
            $encoder.SelectedIndex = 1
            ($perf.Controls | Where-Object Text -eq '低功耗').PerformClick()
            Check ($codec.SelectedIndex -eq 0 -and $encoder.SelectedIndex -eq 0 -and $encoder.Items[1] -eq 'c2.fast (硬件)') 'Preset retained incompatible encoder'
            $encoder.SelectedIndex = 1
            $nav.SelectedItem = '录制'
            $rec = $tabs[$nav.SelectedIndex]
            Check ($rec.Controls.Text -like '960 px*30 帧/秒*3 Mbps*') 'Recording summary did not follow performance'
            ($rec.Controls | Where-Object Text -eq '调整画质').PerformClick()
            Check ($nav.SelectedItem -eq '画质') 'Recording shortcut did not open performance'
            $nav.SelectedItem = '常用'
            ($common.Controls | Where-Object Text -eq '性能监控').Checked = $true
            $console = $common.Controls | Where-Object Text -eq '显示投屏日志窗口'
            $console.Checked = $true
            $warning = $common.Controls | Where-Object Text -like '性能监控将暂停*'
            Check $warning.Visible 'Common settings hid a monitor conflict'
            $console.Checked = $false
            Check ($warning.Text -notlike '性能监控将暂停*') 'Monitor warning did not clear'
            Check ($common.Controls.Text -contains '投屏画面 · 低功耗') 'Missing selected profile'
            ($common.Controls | Where-Object Text -eq '播放设置').PerformClick()
            Check ($nav.SelectedItem -eq '播放') 'Playback shortcut failed'
            $play = $tabs[$nav.SelectedIndex]
            $buffers = @($play.Controls | Where-Object { $_ -is [Windows.Forms.NumericUpDown] } | Sort-Object Top)
            $auto = $play.Controls | Where-Object Text -eq '自动'
            $renderer = $play.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Contains('OpenGL') }
            $decoder = $play.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Contains('软件解码') }
            Check ($null -ne $decoder -and $null -ne $renderer) 'Playback video controls missing'
            Check ($play.Visible -and $auto.Checked -and !$buffers[1].Enabled -and $buffers[1].Value -eq 50) 'Expected automatic audio buffer'
            ($play.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] -and $_.Items.Contains('FLAC（无损）') }).SelectedIndex = 2
            Check ($buffers[1].Value -eq 120) 'FLAC buffer default missing'
            $buffers[0].Value = 80
            $auto.Checked = $false
            $buffers[1].Value = 0
            $auto.Checked = $true
            $auto.Checked = $false
            Check ($buffers[1].Enabled -and $buffers[1].Value -eq 0) 'Manual zero was lost'
            foreach ($choice in @(@('OpenGL ES 2','opengles2'), @('Vulkan','vulkan'), @('GPU','gpu'))) {
                $renderer.SelectedItem = $choice[0]
                Check ($renderer.Vals[$renderer.SelectedIndex] -ceq $choice[1]) "Wrong driver for $($choice[0])"
                $nav.SelectedItem = '常用'
                Check ($common.Controls.Text -contains "电脑播放 · $($choice[0])") 'Renderer summary stale'
                $nav.SelectedItem = '播放'
            }
            $renderer.SelectedItem = 'OpenGL'
            $nav.SelectedItem = '常用'
            Check ($common.Controls.Text -contains '电脑播放 · OpenGL' -and $common.Controls.Text -like '*80 毫秒*0 毫秒*') 'Playback summary stale'
            $size = $videoFields[0]
            $size.Value = 1000
            Check ($common.Controls.Text -contains '投屏画面 · 自定义') 'Manual edit retained a stale preset'
            $size.Value = 960
            foreach ($scale in @(1, 1.5)) {
                $common.Scale([Drawing.SizeF]::new($scale, $scale))
                foreach ($button in @($common.Controls | Where-Object { $_ -is [Windows.Forms.Button] })) {
                    Check ($button.Right -le $common.Width -and $button.Bottom -le $common.Height) 'Shortcut outside settings'
                    foreach ($label in @($common.Controls | Where-Object { $_ -is [Windows.Forms.Label] })) {
                        Check (!$button.Bounds.IntersectsWith($label.Bounds)) "Shortcut covered '$($label.Text)'"
                    }
                }
                $play.Scale([Drawing.SizeF]::new($scale, $scale))
                foreach ($ctrl in $play.Controls) {
                    Check ($ctrl.Right -le $play.Width -and $ctrl.Bottom -le $play.Height) "Playback item '$($ctrl.Text)' clipped at $scale"
                }
                $perf.Scale([Drawing.SizeF]::new($scale, $scale))
                foreach ($ctrl in $perf.Controls) {
                    Check ($ctrl.Right -le $perf.Width -and $ctrl.Bottom -le $perf.Height) "Performance item '$($ctrl.Text)' clipped at $scale"
                }
            }
            ($dlg.Controls | Where-Object Text -eq $action).PerformClick()
        }
        foreach ($action in @('取消','保存')) {
            try { [void](Show-Settings $owner) } finally { Dispose-ControlTree $fixture.Dialog }
            if ($action -eq '取消') {
                Check ($settings.maxSize -eq $defaults.maxSize -and !$settings.perfMonitor -and !$settings.videoEncoder) 'Cancel changed performance settings'
                Check (!$settings.videoBuffer -and !$settings.customAudioBuffer -and !$settings.renderDriver) 'Cancel changed playback'
            }
        }
        Check ($settings.maxSize -eq 960 -and $settings.maxFps -eq 30 -and $settings.bitRate -eq 3 -and $settings.perfMonitor) 'Preset or monitor not saved'
        Check ($settings.videoEncoder -eq 'c2.fast' -and $settings.encoderSerial -eq 'usb-1' -and $settings.encoderCodec -eq 'h264') 'Encoder not bound to device and codec'
        Check ($settings.videoBuffer -eq 80 -and $settings.customAudioBuffer -and $settings.audioBuffer -eq 0 -and $settings.renderDriver -eq 'opengl') 'Playback not saved'
    }

    # 3. Show-NewDisplay card mode: borderless hint wraps inside card bounds
    $fixture.OnShowDialog = {
        param($dlg)
        $cardMode = $dlg.Controls | Where-Object {
            $_ -is [Windows.Forms.Panel] -and ($_.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -ceq '窗口与显示' })
        } | Select-Object -First 1
        Check ($null -ne $cardMode) 'Independent window cardMode was not rendered'
        $display = $dlg.Controls | Where-Object { $_.Controls.Text -contains '应用显示方式' }
        $choices = @($display.Controls | Where-Object { $_ -is [Windows.Forms.RadioButton] })
        Check (($choices.Text -join '|') -ceq '普通窗口|原生桌面|兼容浮窗' -and $choices[0].Checked) 'Missing display choices or wrong default'
        Check ($display.Bottom -lt $cardMode.Top) 'Display choices overlap size controls'
        foreach ($radio in $choices) {
            $radio.Checked = $true
            Check (@($choices | Where-Object Checked).Count -eq 1) 'Mode choices were not exclusive'
            Check ($display.Controls.Text -contains $radio.Tag) 'Display mode help was stale'
            foreach ($item in $display.Controls) {
                Check ($display.ClientRectangle.Contains($item.Bounds)) "Clipped display control $($item.Text)"
                foreach ($other in $display.Controls) {
                    Check ($item -eq $other -or !$item.Bounds.IntersectsWith($other.Bounds)) "Display controls overlap: $($item.Text)"
                }
            }
        }
        $expected = if ($fixture.ResizableSupported) { '*拖动画面移动*' } else { '当前环境仅隐藏标题栏' }
        $capNdMove = $cardMode.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -like $expected } | Select-Object -First 1
        Check ($null -ne $capNdMove -and $capNdMove.MaximumSize.Width -gt 0) 'Card mode borderless hint lacked MaximumSize'
        $capW = [Windows.Forms.TextRenderer]::MeasureText($capNdMove.Text, $capNdMove.Font).Width
        Check (($capNdMove.Left + $capW) -lt $cardMode.Width) 'Card mode borderless hint exceeded card width'
        Check ($capNdMove.Bottom -lt $cardMode.Height) 'Card mode borderless hint clipped past card height'
        $capMode = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -like '*Ctrl+Shift+F8*' } | Select-Object -First 1
        $btnGo = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '打开独立窗口' } | Select-Object -First 1
        Check ($null -ne $capMode -and $capMode.MaximumSize.Width -gt 0) 'NewDisplay caption lacked Ctrl+Shift+F8 hint or MaximumSize'
        Check ($capMode.Bottom -lt $btnGo.Top) "NewDisplay caption ($($capMode.Bottom)) overlapped launch button ($($btnGo.Top))"
        $modeTip = $dlgTip.GetToolTip($capMode)
        Check ($modeTip.Contains("`n手机软键盘：")) 'NewDisplay tooltip was not broken into multiple lines'
        Check ($modeTip.Contains('选择「模拟实体键盘」，保存并重开独立窗口')) 'NewDisplay tooltip did not tell users to save the keyboard setting'
    }
    foreach ($supported in @($true, $false)) {
        $fixture.ResizableSupported = $supported
        $help = Get-BorderlessWindowHelp -Independent
        if ($supported) {
            Check ($help.Tip -like '*拖动窗口边缘*' -and $help.Tip -like '*拖动画面移动*') 'Supported tooltip did not explain both gestures'
        } else {
            Check ($help.Tip -ceq '当前环境仅隐藏标题栏。关闭「隐藏电脑窗口标题栏」后重新打开，即可移动和缩放。') 'Fallback tooltip did not explain how to recover move and resize'
        }
        try {
            [void](Show-NewDisplay $owner 'test-device')
            Check (!$settings.ndDesktopMode -and !$settings.ndFreeform) 'Cancel saved a display choice'
        } finally {
            Dispose-ControlTree $fixture.Dialog
        }
    }

    $fixture.OnShowDialog = {
        param($dlg)
        # Invalid fields keep the dialog open and preserve the values for correction.
        $t1.Text = '000x1280'; $t2.Text = '240'
        $dlg.AcceptButton.PerformClick()
        Check ($e1.Text -and -not $dlg.Tag) 'A zero width was accepted'
        $t1.Text = '720X1280'
        foreach ($invalidDpi in @('0', '999999999999')) {
            $t2.Text = $invalidDpi
            $dlg.AcceptButton.PerformClick()
            Check ($e2.Text -and -not $dlg.Tag -and $t1.Text -ceq '720X1280') 'Invalid DPI closed the dialog or changed the size'
        }
        $t2.Text = '0240'
        $dlg.AcceptButton.PerformClick()
    }
    try {
        $custom = Show-CustomDisplaySize $owner '' ''
        Check ($custom.Size -ceq '720x1280' -and $custom.Dpi -ceq '240') 'Valid custom display values did not reach the caller'
    } finally { Dispose-ControlTree $fixture.Dialog }

    # Quick input follows parsed options, including when a window title looks like a switch.
    & {
        function Start-Process { return [pscustomobject]@{ Id=123; HasExited=$false } }
        $settings = @{ showConsole=$true; extraArgs='' }
        $script:textInputWatch = [Windows.Forms.Timer]::new()
        try {
            foreach ($options in @('--window-title --no-control','--vd-name --no-control','--window-title --no-control -n','--no-control','--keyboard disabled','--video-source=camera')) {
                $settings.extraArgs = $options
                $scrcpyProcs = [Collections.ArrayList]::new()
                [Native.Win]::TrackedInputProcess = 0
                Start-Scrcpy @()
                $expected = $options -cin @('--window-title --no-control', '--vd-name --no-control')
                Check ($scrcpyProcs.Count -eq 1 -and ([Native.Win]::TrackedInputProcess -eq 123) -eq $expected) "Wrong quick input registration for $options"
            }
        } finally { $script:textInputWatch.Dispose(); $script:textInputWatch = $null }
    }

    # 4. Show-ScrcpyTextInput: positioning, layout margins, error recovery, and focus restoration
    $textSendStub = @{ Result = @{ Ok=$false; Reason='modifier' }; Calls = 0 }
    function Send-ScrcpyText {
        param([IntPtr]$Window, [IntPtr]$DialogWindow, $Entry, [string]$Text)
        $textSendStub.Calls++
        return $textSendStub.Result
    }
    $targetWin = [IntPtr]123
    $entryStub = [pscustomobject]@{ TextInputProcessId = 456 }
    [Native.Win]::TestTopmost = $true
    [Native.Win]::TestBounds = @(100, 120, 500, 720)
    [Native.Win]::ActivateCount = 0
    $fixture.OnShowDialog = {
        param($dlg)
        Check ($dlg.StartPosition -eq 'Manual') 'Quick input did not use Manual positioning'
        Check $dlg.TopMost 'Quick input did not inherit topmost state'
        $area = [Windows.Forms.Screen]::FromHandle($targetWin).WorkingArea
        $expX = [Math]::Max($area.Left, [Math]::Min([int]((100 + 500 - $dlg.Width) / 2), [Math]::Max($area.Left, $area.Right - $dlg.Width)))
        $expY = [Math]::Max($area.Top, [Math]::Min([int]((120 + 720 - $dlg.Height) / 2), [Math]::Max($area.Top, $area.Bottom - $dlg.Height)))
        Check ($dlg.Location.X -eq $expX -and $dlg.Location.Y -eq $expY) "Quick input position ($($dlg.Location.X),$($dlg.Location.Y)) did not match target window center ($expX,$expY)"

        $labels = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Label] } | Sort-Object Top)
        $caption = $labels[0]
        $clipHint = $labels[1]
        $inputBox = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] } | Select-Object -First 1
        $cancel = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '取消' } | Select-Object -First 1
        $send = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '发送' } | Select-Object -First 1

        Check ($caption.Left -eq 16 -and $caption.MaximumSize.Width -gt 0 -and $caption.Right -le ($dlg.ClientSize.Width - 16)) 'Quick input caption exceeded horizontal margins'
        Check ($caption.Text -ceq '用 Windows 输入法打字，回车发送，Shift+回车换行。') "Unexpected quick input default caption: '$($caption.Text)'"
        Check ($inputBox.Left -eq 16 -and $inputBox.Right -eq ($dlg.ClientSize.Width - 16) -and $inputBox.Top -gt $caption.Bottom -and $inputBox.Bottom -lt $cancel.Top) 'Quick input textbox misaligned or overlapped caption/buttons'
        Check ($inputBox.Multiline -and $inputBox.WordWrap -and $inputBox.AcceptsReturn -and $inputBox.ScrollBars -eq [Windows.Forms.ScrollBars]::Vertical -and $inputBox.Height -ge 72) 'Quick input textbox is not properly configured as multiline'
        Check ($clipHint.Left -eq 16 -and $clipHint.MaximumSize.Width -gt 0 -and $clipHint.Right -lt $cancel.Left) 'Quick input clipboard hint overlapped cancel button'
        Check ($cancel.Right -lt $send.Left -and $send.Right -eq ($dlg.ClientSize.Width - 16) -and $send.Bottom -le ($dlg.ClientSize.Height - 16)) 'Quick input buttons misaligned'
        Check (-not $send.Enabled) 'Send button should start disabled'

        $onKeyDown = [Windows.Forms.Control].GetMethod('OnKeyDown', [Reflection.BindingFlags]'Instance,NonPublic')
        $inputBox.Text = '第一行'
        $inputBox.SelectionStart = $inputBox.Text.Length
        $inputBox.SelectionLength = 0
        [Native.Win]::TestForeground = $dlg.Handle

        $shiftEnter = [Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Return -bor [Windows.Forms.Keys]::Shift)
        [void]$onKeyDown.Invoke($inputBox, @($shiftEnter))
        Check ($textSendStub.Calls -eq 0) 'Shift+Enter must not invoke Send-ScrcpyText'
        Check ($inputBox.Text -ceq ("第一行" + [Environment]::NewLine)) "Shift+Enter did not insert newline, got '$($inputBox.Text)'"
        Check ($shiftEnter.Handled -and $shiftEnter.SuppressKeyPress) 'Shift+Enter was not marked handled'

        $ctrlA = [Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::A -bor [Windows.Forms.Keys]::Control)
        [void]$onKeyDown.Invoke($inputBox, @($ctrlA))
        Check ($inputBox.SelectionLength -eq $inputBox.Text.Length) 'Ctrl+A did not select all text in multiline quick input'

        $plainEnter = [Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Return)
        [void]$onKeyDown.Invoke($inputBox, @($plainEnter))
        Check ($textSendStub.Calls -eq 1) 'Plain Enter did not invoke Send-ScrcpyText'
        Check ($plainEnter.Handled -and $plainEnter.SuppressKeyPress) 'Plain Enter was not marked handled'

        $inputBox.Text = '你好'
        $textSendStub.Calls = 0
        Check $send.Enabled 'Send button did not enable after typing'
        [Native.Win]::TestForeground = $dlg.Handle
        $send.PerformClick()
        Check ($textSendStub.Calls -eq 1) 'Send click did not invoke Send-ScrcpyText'
        Check ($caption.Text -like '*组合键*' -and $caption.ForeColor -eq $cRed -and $send.Enabled) 'Quick input did not show red modifier error and re-enable send'

        foreach ($failure in @(
            @{ Reason = 'window_gone'; Caption = '投屏窗口已关闭，无法发送。' },
            @{ Reason = 'activate'; Caption = '无法切回投屏窗口，请确认窗口仍在后再试。' },
            @{ Reason = 'send'; Caption = '无法发送粘贴快捷键，请重试。' }
        )) {
            $textSendStub.Result = @{ Ok = $false; Reason = $failure.Reason }
            $send.PerformClick()
            Check ($caption.Text -ceq $failure.Caption -and $send.Enabled) "Incorrect quick input error for $($failure.Reason)"
        }

        $inputBox.Text = '你好世界'
        Check ($caption.Text -ceq '用 Windows 输入法打字，回车发送，Shift+回车换行。' -and $caption.ForeColor -eq $cMuted) 'Quick input did not restore default caption on edit'
        $cancel.PerformClick()
    }
    try {
        [void](Show-ScrcpyTextInput $owner $targetWin $entryStub)
    } finally {
        Dispose-ControlTree $fixture.Dialog
    }
    Check ([Native.Win]::ActivateCount -eq 2 -and [Native.Win]::LastActivateTarget -eq $targetWin -and [Native.Win]::LastActivatePrevious -eq [IntPtr]900) 'Canceling quick input did not restore focus to the target scrcpy window'

    $textSendStub.Result = @{ Ok=$true; Reason='' }
    [Native.Win]::ActivateCount = 0
    $fixture.OnShowDialog = {
        param($dlg)
        $inputBox = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] } | Select-Object -First 1
        $send = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -ceq '发送' } | Select-Object -First 1
        $inputBox.Text = '测试'
        [Native.Win]::TestForeground = $dlg.Handle
        $send.PerformClick()
    }
    try {
        [void](Show-ScrcpyTextInput $owner $targetWin $entryStub)
    } finally {
        Dispose-ControlTree $fixture.Dialog
    }
    Check ([Native.Win]::ActivateCount -eq 1 -and [Native.Win]::LastActivateTarget -eq [IntPtr]900) 'Successful quick input unexpectedly ran cancel focus restoration'
} finally {
    $owner.Font.Dispose()
}

'PASS UI dialogs regression on PowerShell ' + $PSVersionTable.PSVersion
