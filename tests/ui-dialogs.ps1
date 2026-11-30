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
    'defaults'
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
    'New-SegSwitch','New-EscCancel','Get-AppFavorites','Show-Shortcuts','Show-Settings','Show-NewDisplay','Get-BorderlessWindowHelp'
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
$fixture = @{ OnShowDialog = $null; Dialog = $null; ResizableSupported = $true }
function Test-ResizableBorderlessSupported { return $fixture.ResizableSupported }

function New-Dialog($Title, $W, $H, $Owner) {
    $dialog = [pscustomobject]@{
        Title=$Title; ClientSize=[Drawing.Size]::new($W, $H); Font=$Owner.Font; BackColor=$cPaper
        AcceptButton=$null; CancelButton=$null; DialogResult=[Windows.Forms.DialogResult]::Cancel
        Controls=[Collections.ArrayList]::new()
    }
    $dialog | Add-Member ScriptMethod ShowDialog {
        param($Parent)
        if ($fixture.OnShowDialog) { & $fixture.OnShowDialog $this }
        return $this.DialogResult
    }
    $dialog | Add-Member ScriptMethod Close {}
    $fixture.Dialog = $dialog
    return $dialog
}

try {
    # 1. Show-Shortcuts: left Alt+Q consistency and row label/keycap clearance
    $fixture.OnShowDialog = {
        param($dlg)
        $scroll = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.AutoScroll } | Select-Object -First 1
        Check ($null -ne $scroll) 'Shortcuts scroll container was not created'
        $cards = @($scroll.Controls | Where-Object { $_ -is [Windows.Forms.Panel] })
        Check ($cards.Count -ge 4) 'Shortcuts cards were missing'
        $foundExitRow = $false
        $foundMoveRow = $false
        foreach ($card in $cards) {
            $acts = @($card.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Left -eq 12 -and -not $_.AutoSize })
            $kbds = @($card.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Left -gt 100 })
            Check ($acts.Count -gt 0 -and $acts.Count -eq $kbds.Count) 'Shortcuts card row count mismatch'
            for ($i = 0; $i -lt $acts.Count; $i++) {
                $act = $acts[$i]
                $kbd = $kbds[$i]
                if ($act.Text -ceq '退出投屏窗口') {
                    $foundExitRow = $true
                    Check ($kbd.Text -ceq '左 Alt + Q') "Expected '左 Alt + Q' for exit shortcut, got '$($kbd.Text)'"
                }
                if ($act.Text -ceq '移动无边框窗口') {
                    $foundMoveRow = $true
                    Check ($kbd.Text -ceq '左 Alt + 左键拖动') 'Borderless drag shortcut was incorrect'
                }
                Check ($act.Right -lt $kbd.Left) "Shortcut action overlapped keycap on '$($act.Text)'"
                $actW = [Windows.Forms.TextRenderer]::MeasureText($act.Text, $act.Font).Width
                $kbdW = [Windows.Forms.TextRenderer]::MeasureText($kbd.Text, $kbd.Font).Width
                Check (($act.Width - $actW) -ge 8) "Shortcut action '$($act.Text)' width $($act.Width) too tight for text $actW"
                Check (($kbd.Width - $kbdW) -ge 12) "Shortcut keycap '$($kbd.Text)' width $($kbd.Width) too tight for text $kbdW"
            }
        }
        Check $foundExitRow 'Exit shortcut row was not found in Show-Shortcuts'
        Check ($foundMoveRow -eq $fixture.ResizableSupported) 'Shortcuts advertised the wrong borderless capabilities'
    }
    foreach ($supported in @($true, $false)) {
        $fixture.ResizableSupported = $supported
        try {
            [void](Show-Shortcuts $owner)
        } finally {
            Dispose-ControlTree $fixture.Dialog
        }
    }

    # 2. Show-Settings: control tab clearance + symmetric preset & noControl linkage
    $fixture.OnShowDialog = {
        param($dlg)
        Check ($dlg.ClientSize.Height -ge 372) 'Settings dialog height was not expanded for control tab spacing'
        $bottomButtons = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -cin @('保存','取消','恢复默认') })
        Check ($bottomButtons.Count -eq 3) 'Settings bottom buttons missing'
        foreach ($btn in $bottomButtons) {
            Check ($btn.Bottom -le ($dlg.ClientSize.Height - 10)) "Settings button '$($btn.Text)' bottom margin too small"
        }

        $nav = $dlg.Controls | Where-Object { $_ -is [Windows.Forms.ListBox] } | Select-Object -First 1
        $panels = @($dlg.Controls | Where-Object { $_ -is [Windows.Forms.Panel] -and $_.Width -gt 400 })
        Check ($panels.Count -eq 8) 'Settings did not create all 8 panels'

        $chkAudio = $panels[0].Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -eq '把手机声音也传到电脑' } | Select-Object -First 1
        $tabAudio = $panels[2]
        $chkAudio2 = $tabAudio.Controls | Where-Object { $_ -is [Windows.Forms.CheckBox] -and $_.Text -eq '把手机声音也传到电脑' } | Select-Object -First 1
        $audioCombos = @($tabAudio.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] })
        Check ($audioCombos.Count -eq 2) 'Audio tab combos were missing'
        Check ($audioCombos[0].Enabled -eq $chkAudio2.Checked -and $audioCombos[1].Enabled -eq $chkAudio2.Checked) 'Audio combos initial enabled state did not match checkbox'
        $chkAudio2.Checked = $false
        Check (-not $chkAudio.Checked -and -not $audioCombos[0].Enabled -and -not $audioCombos[1].Enabled) 'Unchecking audio did not disable audio combos or sync common tab'
        $chkAudio.Checked = $true
        Check ($chkAudio2.Checked -and $audioCombos[0].Enabled -and $audioCombos[1].Enabled) 'Re-checking audio in common tab did not re-enable audio combos'
        foreach ($index in @(4, 5)) {
            $borderlessHelp = $panels[$index].Controls | Where-Object {
                $_ -is [Windows.Forms.Label] -and $_.Text -match '拖动画面移动|当前环境仅隐藏标题栏'
            } | Select-Object -First 1
            $expected = if ($fixture.ResizableSupported) { '*拖动画面移动*' } else { '*当前环境仅隐藏标题栏' }
            Check ($null -ne $borderlessHelp -and $borderlessHelp.Text -like $expected) 'Settings showed the wrong borderless hint'
        }
        $nav.SelectedIndex = 3
        $tabCtrl = $panels[3]
        Check $tabCtrl.Visible 'Selecting the control nav item did not show the control tab'
        foreach ($ctrl in $tabCtrl.Controls) {
            Check ($ctrl.Right -le $tabCtrl.Width) "Control tab item '$($ctrl.Text)' exceeded panel width"
            Check ($ctrl.Bottom -le ($tabCtrl.Height - 6)) "Control tab item '$($ctrl.Text)' clipped near panel bottom ($($ctrl.Bottom)/$($tabCtrl.Height))"
        }

        $combos = @($tabCtrl.Controls | Where-Object { $_ -is [Windows.Forms.ComboBox] } | Sort-Object Top)
        $cbKb = $combos[0]
        $cbMouse = $combos[1]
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
    foreach ($supported in @($true, $false)) {
        $fixture.ResizableSupported = $supported
        try {
            [void](Show-Settings $owner)
        } finally {
            Dispose-ControlTree $fixture.Dialog
        }
    }

    # 3. Show-NewDisplay card mode: borderless hint wraps inside card bounds
    $fixture.OnShowDialog = {
        param($dlg)
        $cardMode = $dlg.Controls | Where-Object {
            $_ -is [Windows.Forms.Panel] -and ($_.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -ceq '窗口与显示' })
        } | Select-Object -First 1
        Check ($null -ne $cardMode) 'Independent window cardMode was not rendered'
        $expected = if ($fixture.ResizableSupported) { '*拖动画面移动*' } else { '当前环境仅隐藏标题栏' }
        $capNdMove = $cardMode.Controls | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -like $expected } | Select-Object -First 1
        Check ($null -ne $capNdMove -and $capNdMove.MaximumSize.Width -gt 0) 'Card mode borderless hint lacked MaximumSize'
        $capW = [Windows.Forms.TextRenderer]::MeasureText($capNdMove.Text, $capNdMove.Font).Width
        Check (($capNdMove.Left + $capW) -lt $cardMode.Width) 'Card mode borderless hint exceeded card width'
        Check ($capNdMove.Bottom -lt $cardMode.Height) 'Card mode borderless hint clipped past card height'
    }
    foreach ($supported in @($true, $false)) {
        $fixture.ResizableSupported = $supported
        $help = Get-BorderlessWindowHelp -Independent
        if ($supported) {
            Check ($help.Tip -like '*拖动窗口边缘*' -and $help.Tip -like '*拖动画面移动*') 'Supported tooltip did not explain both gestures'
        } else {
            Check ($help.Tip -ceq '当前环境仅隐藏标题栏。关闭「无边框窗口」后重新打开，即可移动和缩放。') 'Fallback tooltip did not explain how to recover move and resize'
        }
        try {
            [void](Show-NewDisplay $owner 'test-device')
        } finally {
            Dispose-ControlTree $fixture.Dialog
        }
    }
} finally {
    $owner.Font.Dispose()
}

'PASS UI dialogs regression on PowerShell ' + $PSVersionTable.PSVersion
