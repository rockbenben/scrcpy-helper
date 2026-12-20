$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $PSScriptRoot) 'scrcpy-helper.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join "`n") }
foreach ($name in @('Get-SessionView','New-ScreenLaunch','Test-LaunchTarget','Start-DeviceScan','Start-UiTask','Complete-MainFlow','Reconnect-LastAsync','Wait-DeviceScan','Invoke-DeviceScan',
        'Get-AdbDeviceState','Test-Wireless','Test-TcpAddress','Test-MdnsSerial','Get-DeviceConnectionGroups','Get-DeviceMirrorTargets',
        'Select-CurrentDeviceConnection','Remove-PreferredDeviceConnection','Update-FmDeviceList','Update-FmButtons',
        'Start-WirelessMirror','Resolve-Target','Get-RecordingExtension','Get-RecordingArgs','Get-MirrorArgs',
        'Get-VideoArgs','Get-DisplayCompatibilityArgs','Get-HwDecArgs','Get-AudioArgs','Get-ControlArgs','Get-WindowArgs','Get-PerformancePresetName')) {
    $definition = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
    }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Check($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Get-Action($Scope, [string]$Name) {
    $assignment = $Scope.Find({ param($node)
        $node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq ('$' + $Name)
    }, $true)
    return $assignment.Right.Expression.ScriptBlock.GetScriptBlock()
}
function Get-ClickAction([string]$Name) {
    $click = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_Click' -and
        $node.Expression.VariablePath.UserPath -ceq $Name
    }, $true)
    return $click.Arguments[0].ScriptBlock.GetScriptBlock()
}
$fileManager = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Show-FileManager'
}, $true)
$refreshButton = $fileManager.Find({ param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_Click' -and
    $node.Expression.VariablePath.UserPath -eq 'btnRefresh'
}, $true).Arguments[0].ScriptBlock.GetScriptBlock()
$refresh = Get-Action $fileManager 'refresh'
$updateButtons = Get-Action $fileManager 'updateButtons'
$renderStatus = Get-Action $ast 'renderStatus'
$renderConnectedStatus = Get-Action $ast 'renderConnectedStatus'
$updateStatus = Get-Action $ast 'updateStatus'
$openDevices = Get-Action $ast 'openDevices'
$deviceManager = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Show-DeviceManager'
}, $true)

$cableBranch = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.IfStatementAst] -and $node.Clauses[0].Item1.Extent.Text -ceq '$pick.Tag -eq ''cable'''
}, $true)
$continueByCable = [scriptblock]::Create(($cableBranch.Clauses[0].Item2.Statements.Extent.Text -join "`n"))

$adb = 'fixture-adb'
$form = @{ Visible=$true; IsDisposed=$false }
$dlg = @{ Visible=$true; IsDisposed=$false }
$script:fmFlow = @{ Busy=$false }
$script:mainFlow = @{ Busy=$false; RefreshPending=$false }
$script:closeState = @{ InProgress=$false }
$fixture = @{}
$cRed = [Drawing.Color]::Red; $cMuted = [Drawing.Color]::Gray
$cTagBg = [Drawing.Color]::Beige; $cGreenBg = [Drawing.Color]::Honeydew; $cGreen = [Drawing.Color]::Green
$settings = @{ autoConnect=$false }
$lblStatus = @{ Text='' }; $lblDevInfo = @{ Text='' }
$statusTip = '点击打开「设备管理」。切回窗口时会自动刷新。'
$tt = [pscustomobject]@{ Tip='' }
$tt | Add-Member ScriptMethod SetToolTip { param($Control, $Text) $this.Tip = $Text }
$script:devInfo = @{ 'old-usb'=@{}; 'new-usb'=@{} }
$header = "List of devices attached`r`n"
$results = @(
    @{ Name='cancel'; Command=@{ Cancelled=$true }; Outcome='cancel' }
    @{ Name='timeout'; Command=@{ TimedOut=$true; Stdout="${header}old-usb`tdevice`r`n" }; Outcome='failed'; Detail='等待 ADB 返回设备列表超时。' }
    @{ Name='command failure'; Command=@{ ExitCode=1; Stderr='ADB startup failed'; Stdout=$header }; Outcome='failed'; Detail='ADB startup failed' }
    @{ Name='invalid response'; Command=@{ Stdout="unrelated output`r`nold-usb`tdevice`r`n" }; Outcome='failed'; Detail='ADB 返回的设备列表格式异常。' }
    @{ Name='no attached devices'; Command=@{ Stdout=$header }; Outcome='empty'; Status='○ 未连接'; Tip=$statusTip }
    @{ Name='only offline'; Command=@{ Stdout="${header}old-usb`toffline`r`n" }; Outcome='empty'; Status='○ 手机离线'; Tip='检查 Wi-Fi' }
    @{ Name='only no permissions'; Command=@{ Stdout="${header}perm-usb`tno permissions (missing udev rules)`r`n" }; Outcome='empty'; Status='○ 无设备权限'; Tip='系统拒绝访问这台 USB 设备' }
    @{ Name='no permissions semicolon takes precedence over offline'; Command=@{ Stdout="${header}old-usb`toffline`r`nperm-usb`tno permissions;`r`n" }; Outcome='empty'; Status='○ 无设备权限'; Tip='系统拒绝访问这台 USB 设备' }
    @{ Name='authorization takes precedence over no permissions and offline'; Command=@{ Stdout="${header}old-usb`toffline`r`nperm-usb`tno permissions`r`nunauth`tunauthorized`r`n" }; Outcome='empty'; Status='○ 等待手机授权'; Tip='允许 USB 调试' }
    @{ Name='selected device still online'; Command=@{ Stdout="${header}new-usb`tdevice`r`nold-usb`tdevice`r`nunauth`tunauthorized`r`n" }; Outcome='online'; Serial='old-usb'; Status='● 已连接 USB'; Tip=$statusTip }
    @{ Name='only a new device remains'; Command=@{ Stdout="${header}old-usb`toffline`r`nnew-usb`tdevice`r`n" }; Outcome='online'; Serial='new-usb'; Status='● 已连接 USB'; Tip=$statusTip }
)

function Wait-UiTask {
    param($Owner, [scriptblock]$Work, $Inputs)
    $fixture.Owner = $Owner
    $Control = @{ Cancelled=$false }
    $InfoCache = $script:devInfo
    $value = & $Work
    # The modal task suppresses delivery of a cancelled job.
    if ($Control.Cancelled) { return @{ Success=$false; Cancelled=$true } }
    return $value
}
function Invoke-ShortCommand {
    param($FilePath, [string[]]$ArgumentList, [int]$TimeoutMs, $Control)
    Check ($FilePath -ceq $adb) 'Unexpected ADB executable'
    $result = @{ Started=$true; ExitCode=0; TimedOut=$false; Cancelled=$false; Stdout=''; Stderr=''; Error='' }
    $command = if ($ArgumentList[0] -eq 'devices') {
        if ($fixture.Commands) { $fixture.Commands.Dequeue() } else { $fixture.Command }
    } else {
        Check (($ArgumentList[2..4] -join ' ') -ceq 'shell getprop ro.serialno') 'Unexpected ADB command'
        $fixture.Identities[$ArgumentList[1]]
    }
    if ($command.ReadyAfterMs -gt $TimeoutMs) {
        return [pscustomobject]@{ Started=$true; TimedOut=$true; Cancelled=$false; ExitCode=$null; Stdout=''; Stderr=''; Error='' }
    }
    foreach ($key in $command.Keys) { $result[$key] = $command[$key] }
    $Control.Cancelled = $result.Cancelled
    return [pscustomobject]$result
}
function Get-ReachableAddrs {
    param($Candidates, $TimeoutMs)
    Check (-not $Candidates.Count) 'A local refresh tried to reconnect remembered devices'
}
function Invoke-MainFlow { param($Body, $Owner, $Flag) & $Body }
function Show-DeviceQueryFailure { $fixture.QueryErrors++ }
function Show-ResultDialog {
    param($Owner, $Title, $Heading, $Body, $Detail, $Choices)
    if ($Choices -contains 'continue') { return 'continue' }
    if ($Choices -contains 'ip') { $fixture.NoDevicePrompts++; return 'cancel' }
    $fixture.QueryErrors++
    $fixture.Detail = $Detail
    return 'ok'
}
function Select-Device { param($Owner, $Devices, $Title) return $Devices[-1] }
function Get-FriendlyName { param($Serial, [switch]$CachedOnly) return $Serial }
function Get-DevInfo { param($Serial, [switch]$CachedOnly) return $script:devInfo[$Serial] }
function Fm-ListDir {
    param($Owner, $Serial, $Path)
    [void]$fixture.Reads.Add($Serial)
    return @{ Ok=$true; Items=@(); Hidden=0 }
}

# Closing the modal window restores the old status before the current device list is requested.
& {
    $lblStatus.Text = '● 已连接 无线'
    $lblDevInfo.Text = 'old wireless phone'
    function Invoke-MainFlow {
        param($Body)
        $previous = $lblStatus.Text
        $script:mainFlow.Busy = $true
        try { & $Body } finally { $lblStatus.Text = $previous; $script:mainFlow.Busy = $false }
    }
    function Show-DeviceManager { param($Owner) $fixture.ManagerOpened = $true }
    function Start-UiTask {
        param($Owner, $Kind, $OnDone, $OnFinally, $Inputs)
        Check (-not $script:mainFlow.Busy) 'Status refresh was requested while the main flow was busy'
        Check ($Kind -ceq 'status') 'Closing device management must use the shared status queue'
        Check ($lblStatus.Text -ceq '◌ 检测中…' -and -not $lblDevInfo.Text) 'Stale connection remained visible while refreshing'
        $fixture.Scan = $OnDone
    }
    & $openDevices
    Check ($fixture.ManagerOpened -and $fixture.Scan) 'Closing device management never requested a new status'
    & $fixture.Scan @{ Success=$true; Devices=@() }
    Check ($lblStatus.Text -ceq '○ 未连接') 'Main window stayed connected after the only device was disconnected'
    & $fixture.Scan @{ Success=$true; Devices=@('new-usb') }
    Check ($lblStatus.Text -ceq '● 已连接 USB' -and $lblDevInfo.Text -ceq 'new-usb') 'Main window did not show the other connected device'
}

& {
    function Start-NextDeviceScan {}
    function Set-BusyLook {}
    $script:restoreHint = {}
    $script:deviceScanState = @{ Active=@{ Kind='camera' }; Pending=[Collections.ArrayList]::new(); Closing=$false }
    $script:mainFlow.Busy = $true
    $flow = @{ Flag=$script:mainFlow; IsMain=$true; Owner=$form }
    & $updateStatus
    & $updateStatus
    Check ($script:mainFlow.RefreshPending -and $script:deviceScanState.Pending.Count -eq 0) 'Refresh requests were lost or queued during a busy main operation'
    Complete-MainFlow $flow
    & $updateStatus
    Check (-not $script:mainFlow.RefreshPending -and $script:deviceScanState.Pending.Count -eq 1) 'Deferred and concurrent refresh requests were not coalesced behind a background job'

    $job = $script:deviceScanState.Pending[0]
    $script:deviceScanState.Pending.Clear()
    $script:mainFlow.Busy = $true
    $lblStatus.Text = '○ 正在处理…'
    & $job.OnDone @{ Success=$true; Devices=@('old-usb') }
    Check ($lblStatus.Text -ceq '○ 正在处理…' -and $script:mainFlow.RefreshPending) 'A result arriving during another operation replaced the busy state or was lost'
    Complete-MainFlow $flow
    Check ($script:deviceScanState.Pending.Count -eq 1) 'Main flow did not retry the refresh whose result became stale'
    & $script:deviceScanState.Pending[0].OnDone @{ Success=$true; Devices=@() }
    Check ($lblStatus.Text -ceq '○ 未连接') 'The retried refresh did not render the latest status'
}

& {
    function Test-AutoConnectExcluded { return $false }
    function Add-KnownDevice {}
    function Start-UiTask {
        param($Owner, $Kind, $OnDone, $OnFinally, $Inputs)
        Check ($Kind -ceq 'reconnect') 'Rendering a reconnect result queued an extra scan'
        $fixture.Reconnect = @{ OnDone=$OnDone; OnFinally=$OnFinally; Inputs=$Inputs }
    }
    $script:reconnectState = @{ InFlight=$false }
    $settings = @{ autoConnect=$true; lastWirelessAddr='192.0.2.20:5555' }
    & $renderStatus @{ Success=$true; Devices=@() }
    Check ($script:reconnectState.InFlight -and $lblStatus.Text -ceq '○ 未连接') 'An empty list did not start a reconnect'
    & $fixture.Reconnect.OnDone @{ Success=$true; Devices=@() }
    Check ($lblStatus.Text -ceq '○ 未连接') 'An unsuccessful reconnect changed the current status'
    & $fixture.Reconnect.OnDone @{ Success=$true; Devices=@($settings.lastWirelessAddr) }
    Check ($lblStatus.Text -ceq '● 已连接 无线' -and $lblDevInfo.Text -ceq $settings.lastWirelessAddr) 'Reconnect did not immediately render the returned device list'
    & $fixture.Reconnect.OnFinally
    Check (-not $script:reconnectState.InFlight) 'The reconnect guard was not released'
}

& {
    $refresh = Get-Action $deviceManager 'refresh'
    $renderDevices = Get-Action $deviceManager 'renderDevices'
    $updateButtons = Get-Action $deviceManager 'updateButtons'
    $rowDouble = Get-Action $deviceManager 'rowDouble'
    function Get-SessionView { @{ Serials=@($fixture.LocalProcesses); Mirroring=@($fixture.LocalProcesses); Background=@() } }
    function Test-AutoConnectExcluded { return $false }
    $castSelected = { $fixture.Casts++ }
    $connectSelected = { $fixture.Connects++ }
    $fixture = @{ Command=@{ TimedOut=$true }; QueryErrors=0; Casts=0; Connects=0 }
    $serial = '192.0.2.20:5555'
    $script:devInfo[$serial] = @{}
    $script:knownDevices = @{}
    $state = @{ Active=@(); Groups=@(Get-DeviceConnectionGroups @($serial)); Expanded=@{}; SnapshotReady=$true }
    $row = [System.Windows.Forms.ListViewItem]::new('old device')
    $row.Tag = @{ Serial=$serial; Connected=$true; Wireless=$true }
    $row.ForeColor = $cGreen
    $lv = [pscustomobject]@{ Items=[Collections.ArrayList]::new(); SelectedItems=@($row) }
    $lv | Add-Member ScriptMethod BeginUpdate {}
    $lv | Add-Member ScriptMethod EndUpdate {}
    [void]$lv.Items.Add($row)
    $noDeviceHint = 'empty device list'
    $capNoDev = @{ Visible=$false; Text=$noDeviceHint }
    foreach ($name in @('btnConnect','btnCast','btnStop','btnAll','btnDefault','btnDisc','btnRename','btnForget','btnAuto')) {
        Set-Variable -Name $name -Value @{ Enabled=$false; Text='' }
    }
    & $updateButtons
    Check ($btnCast.Enabled -and $btnAll.Enabled -and $btnDisc.Enabled -and $btnDefault.Enabled) 'Online row did not enable its actions before failure'
    & $refresh
    Check ($fixture.QueryErrors -eq 1 -and $capNoDev.Visible -and $capNoDev.Text.Contains('连接状态待确认')) 'Failed manager refresh did not leave a persistent status hint'
    Check (-not $state.SnapshotReady -and [object]::ReferenceEquals($lv.Items[0],$row) -and $row.ForeColor -eq $cMuted) 'The cached device list was not retained and dimmed'
    Check (-not ($btnCast.Enabled -or $btnAll.Enabled -or $btnDisc.Enabled -or $btnDefault.Enabled)) 'Online actions stayed enabled on a stale list'
    & $rowDouble
    $fixture.LocalProcesses = @($serial)
    & $updateButtons
    Check ($btnStop.Enabled -and $btnRename.Enabled -and $btnAuto.Enabled) 'Actions independent of ADB status were disabled'

    $row.Tag.Connected = $false
    & $updateButtons
    & $rowDouble
    Check (-not ($btnConnect.Enabled -or $btnForget.Enabled -or $fixture.Casts -or $fixture.Connects)) 'A stale cached row could still trigger a connection-dependent action'
    $fixture.Command = @{ Stdout="${header}$serial`tdevice`r`n" }
    $fixture.LocalProcesses = @()
    & $refresh
    $lv.SelectedItems = @($lv.Items[0])
    & $updateButtons
    Check ($state.SnapshotReady -and -not $capNoDev.Visible -and $capNoDev.Text -ceq $noDeviceHint) 'A successful refresh did not clear the pending-status hint'
    Check ($btnCast.Enabled -and $btnAll.Enabled -and $btnDisc.Enabled -and $btnDefault.Enabled) 'Actions stayed disabled after a successful refresh'
}

& {
    function Start-UiTask {
        param($Owner, $Kind, $OnDone, $OnFinally, $Inputs)
        $fixture.ScanInputs = $Inputs
    }
    Start-DeviceScan -Owner $form -Kind 'status'
    $fixture.Command = @{ ReadyAfterMs=5200; Stdout="${header}old-usb`tdevice`r`n" }
    $scanInputs = $fixture.ScanInputs
    $result = Invoke-DeviceScan @scanInputs -InfoCache $script:devInfo -Control @{ Cancelled=$false }
    Check ($result.Success -and $result.Devices -contains 'old-usb') 'A slow ADB cold start was interrupted before the USB device could appear'
    $result = Wait-DeviceScan $form
    Check ($result.Success -and $result.Devices -contains 'old-usb') 'A manual device query interrupted a slow ADB cold start'
    foreach ($second in @(@{ Stdout=$header }, @{ ExitCode=1; Stderr='still unavailable' })) {
        $fixture.Commands = [Collections.Queue]::new()
        $fixture.Commands.Enqueue(@{ TimedOut=$true })
        $fixture.Commands.Enqueue($second)
        $scanInputs = $fixture.ScanInputs
        $result = Invoke-DeviceScan @scanInputs -InfoCache $script:devInfo -Control @{ Cancelled=$false }
        Check ($fixture.Commands.Count -eq 0) 'Status query did not retry once'
        Check ($result.Success -eq [bool]$second.Stdout) 'Status query did not use the retry result'
    }
    $fixture.Commands.Enqueue(@{ Cancelled=$true })
    $fixture.Commands.Enqueue(@{ Stdout=$header })
    $result = Invoke-DeviceScan @scanInputs -InfoCache $script:devInfo -Control @{ Cancelled=$false }
    Check ($result.Cancelled -and $fixture.Commands.Count -eq 1) 'Status query retried after cancellation'
}

& {
    $selectWirelessDevice = Get-Action $ast 'selectWirelessDevice'
    $syncDeviceCard = Get-Action $ast 'syncDeviceCard'
    $syncLiveSession = {}; $syncFindPhoneButton = {}; $layoutMainBody = {}
    $script:restoreHint = {}
    $script:deviceScanState = @{ Closing=$false }
    $fixture = @{}
    $serial = '192.0.2.20:5555'
    $devices = @('old-usb', '192.0.2.10:5555', $serial)
    $script:uiState = @{ SelectedSerial='old-usb' }
    $settings = @{ autoConnect=$false; defaultDevice='old-usb'; audioOn=$false; stayAwake=$true }
    $scrcpyProcs = @()
    $btnDevices = @{}; $lblFooterMeta = @{}; $lblCardMeta = @{}; $pnlGuide = @{}
    foreach ($name in 'pnlDevTop','btnDevName','btnCastHero','btnWirelessHero') {
        $control = [pscustomobject]@{ Cursor=$null; CardData=@{}; Height=20 }
        $control | Add-Member ScriptMethod Invalidate {}
        Set-Variable -Name $name -Value $control
    }

    function Invoke-MainFlow {
        param($Body, $Source, [switch]$WithDevices, [switch]$Launch)
        $script:mainFlow.Busy = $true
        try { & $Body $devices }
        finally { Complete-MainFlow @{ Flag=$script:mainFlow; IsMain=$true; Owner=$form } }
    }
    function Set-BusyLook {}
    function Save-Settings {}
    function Touch-KnownDevice {}
    function Add-KnownDevice {}
    function Start-UiTask {
        param($Owner, $Kind, $OnDone)
        Check ($Kind -eq 'status' -and -not $script:mainFlow.Busy) 'Wireless refresh did not use the main flow status queue'
        $fixture.Scan = $OnDone
        $fixture.Scans++
    }
    function Wait-UiTask {
        param($Inputs)
        Check ($Inputs.Serial -ceq 'old-usb') 'Wireless switch did not target the selected USB device'
        return $fixture.Connection
    }
    function Start-Scrcpy {
        param([Alias('Options')]$Arguments, [switch]$Recording, [switch]$PassThru)
        if ($fixture.Connection -and -not $Recording) {
            Check $script:mainFlow.RefreshPending 'Wireless connection did not request a refresh before launch'
        }
        if ($Recording) { $fixture.Recording = $Arguments }
        else { $fixture.Mirror = $Arguments }
    }
    function Update-ProcessLifecycle {}
    function Resolve-RecordingPath { return @{ Mode='fixed'; Path='C:\recordings\screen.mp4' } }

    $wirelessClick = Get-ClickAction 'btnWirelessHero'
    $fixture.Connection = @{ Cancelled=$true }
    & $wirelessClick
    Check ($script:uiState.SelectedSerial -ceq 'old-usb' -and -not $fixture.Scans -and -not $fixture.Mirror) 'A cancelled switch changed the current device or started mirroring'

    $fixture.Connection = @{ Address=$serial }
    & $wirelessClick
    Check ($fixture.Mirror[1] -ceq $serial -and $fixture.Scans -eq 1) 'Successful switch did not launch wirelessly and request one fresh scan'
    & $fixture.Scan @{ Success=$true; Devices=$devices }
    Check ($script:uiState.SelectedSerial -ceq $serial -and $script:uiState.PillText -ceq 'Wi-Fi') 'The device card did not switch to Wi-Fi with USB still attached'
    Check ($btnCastHero.CardData.Sub -ceq "投屏 $serial · Wi-Fi") 'Multi-device hero subtitle did not identify the selected device'
    Check ($settings.lastWirelessAddr -ceq $serial) 'The scan replaced the selected wireless address with the first wireless device'

    & (Get-ClickAction 'btnRecord')
    Check ($fixture.Recording[1] -ceq $serial -and $fixture.Recording -ccontains '--keep-active') 'The next recording did not use the selected wireless connection'

    $fixture.Connection = $null
    $script:showTempHint = { param($Text) $fixture.Hint = $Text }
    $devMenu = [pscustomobject]@{ Items=[Collections.ArrayList]::new() }
    $devMenu | Add-Member ScriptMethod Show {}
    $menuClick = Get-ClickAction 'btnDevName'
    $castClick = Get-ClickAction 'btnCastHero'
    foreach ($target in @(
        @{ Index=0; Serial='old-usb'; Pill='USB' },
        @{ Index=2; Serial=$serial; Pill='Wi-Fi' }
    )) {
        & $menuClick
        $devMenu.Items[$target.Index].PerformClick()
        Check ($script:uiState.SelectedSerial -ceq $target.Serial -and $script:uiState.PillText -ceq $target.Pill) 'Device menu did not update the current selection and connection badge'
        Check ($fixture.Hint -ceq "已切换当前设备：$($target.Pill) · $($target.Serial)") 'Device selection hint did not show the connection type before the device name'
        & $fixture.Scan @{ Success=$true; Devices=$devices }
        & $menuClick
        Check ($devMenu.Items[$target.Index].Text.StartsWith('✓ ')) 'Device menu checkmark did not follow the selection after refresh'
        & $castClick
        Check (($fixture.Mirror[0..1] -join ' ') -ceq "-s $($target.Serial)") 'Start mirroring did not use the connection chosen in the device menu'
    }
    & $syncDeviceCard @{ Success=$true; Devices=@() }
    $singleUsb = 'USB-RECONNECTED'
    & $syncDeviceCard @{ Success=$true; Devices=@($singleUsb) }
    Check ($script:uiState.SelectedSerial -ceq $singleUsb -and $script:uiState.DevTitle -ceq $singleUsb) 'The first USB device after disconnect was reduced to its first character'
    Check ($script:uiState.OnlineDevices[0] -ceq $singleUsb) 'The single-device snapshot lost its array shape'
}

function Start-WirelessMirror { param($Owner, $Serial) $fixture.WirelessTarget = $Serial }
foreach ($case in $results) {
    $fixture = @{ Command=$case.Command; QueryErrors=0; NoDevicePrompts=0 }
    & $continueByCable
    $label = $case.Name
    Check ($fixture.QueryErrors -eq [int]($case.Outcome -eq 'failed')) "Cable wizard query feedback was wrong for $label"
    Check ($fixture.NoDevicePrompts -eq [int]($case.Outcome -eq 'empty')) "Cable wizard showed the wrong no-device prompt for $label"
    Check ($fixture.WirelessTarget -ceq $case.Serial) "Cable wizard chose an unexpected target for $label"
    Check ([object]::ReferenceEquals($fixture.Owner,$form)) "Cable wizard ran under the wrong owner for $label"

    if ($case.Outcome -ne 'cancel') {
        $snapshot = Wait-DeviceScan $form
        & $renderStatus $snapshot
        $expectedStatus = if ($case.Outcome -eq 'failed') { '○ 状态待确认' } else { $case.Status }
        $expectedTip = if ($case.Outcome -eq 'failed') { '暂时无法确认手机连接状态' } else { $case.Tip }
        Check ($lblStatus.Text -ceq $expectedStatus -and $tt.Tip.Contains($expectedTip)) "Main window device status was wrong for $label"
    }

    $fixture = @{ Command=$case.Command; QueryErrors=0; Reads=[Collections.ArrayList]::new() }
    $state = @{ Serial='old-usb'; Serials=@('old-usb'); Path='/sdcard'; Rebuilding=$false }
    $oldRow = [pscustomobject]@{ Tag=@{ Name='cached file' } }
    $lv = [pscustomobject]@{ Items=[Collections.ArrayList]::new(); SelectedItems=@(); IsDisposed=$false; AllowDrop=$true }
    $lv | Add-Member ScriptMethod BeginUpdate {}
    $lv | Add-Member ScriptMethod EndUpdate {}
    [void]$lv.Items.Add($oldRow)
    $cmbDev = @{ Items=[Collections.ArrayList]::new(); SelectedIndex=0 }
    [void]$cmbDev.Items.Add('old device')
    $lblInfo = @{ Text='previous list' }; $txtPath = @{}
    $btnUpload = @{ Enabled=$true }; $btnNew = @{ Enabled=$true }
    $btnDownload = @{}; $btnDel = @{}; $btnRename = @{}; $btnUp = @{}; $btnGo = @{}
    $lnkHome = @{}; $lnkDl = @{}; $lnkDcim = @{}; $lnkPic = @{}; $lnkRoot = @{}
    $deviceControls = @($btnUpload, $btnNew, $btnGo, $txtPath, $lnkHome, $lnkDl, $lnkDcim, $lnkPic, $lnkRoot)
    $script:fmShellMode = 'cached'
    & $refreshButton
    Check ($fixture.QueryErrors -eq [int]($case.Outcome -eq 'failed')) "File manager query feedback was wrong for $label"
    Check ([object]::ReferenceEquals($fixture.Owner,$dlg)) "File manager scan ran under the wrong owner for $label"
    if ($case.Outcome -eq 'online') {
        Check ($fixture.Reads.Count -eq 1 -and $fixture.Reads[0] -ceq $case.Serial) "File manager chose an unexpected target for $label"
        Check ($state.Serial -ceq $case.Serial -and $state.Serials[$cmbDev.SelectedIndex] -ceq $case.Serial -and $btnUpload.Enabled) "File manager did not select the online device for $label"
        Check ($null -eq $script:fmShellMode) 'File manager did not invalidate the shell cache after a successful scan'
    } elseif ($case.Outcome -eq 'empty') {
        Check ($fixture.Reads.Count -eq 0 -and -not $state.Serial -and $state.Serials.Count -eq 0) 'File manager kept the stale target after a successful empty scan'
        Check ($cmbDev.SelectedIndex -eq -1 -and $lv.Items.Count -eq 0 -and -not $btnUpload.Enabled -and -not $btnNew.Enabled -and -not $lv.AllowDrop) 'File manager did not clear and disable the empty view'
        $fixture.Command = $results[-1].Command
        & $refreshButton
        Check ($fixture.Reads.Count -eq 1 -and $fixture.Reads[0] -ceq 'new-usb' -and $btnUpload.Enabled -and $lv.AllowDrop) 'File manager did not recover after a device reconnected'
    } else {
        Check ($fixture.Reads.Count -eq 0 -and $state.Serial -ceq 'old-usb' -and $cmbDev.Items[0] -ceq 'old device') "File manager refreshed the stale device after $label"
        Check ([object]::ReferenceEquals($lv.Items[0],$oldRow) -and $script:fmShellMode -ceq 'cached') "File manager mutated a previous snapshot after $label"
    }
    if ($case.Outcome -ceq 'failed') {
        Check ($fixture.Detail -ceq $case.Detail) "File manager lost the ADB failure diagnostic for $label"
    }
}

& {
    $refresh = Get-Action $deviceManager 'refresh'
    $renderDevices = Get-Action $deviceManager 'renderDevices'
    $updateButtons = Get-Action $deviceManager 'updateButtons'
    $selectConnection = Get-Action $deviceManager 'selectConnection'
    $toggleGroup = Get-Action $deviceManager 'toggleGroup'
    $castAll = Get-Action $deviceManager 'castAll'
    $clickAll = Get-ClickAction 'btnAll'
    $wifi = '192.0.2.20:5555'
    $usb = 'phone-one-usb'
    $script:uiState = @{ SelectedSerial=$wifi; PreferredSerials=@() }
    $script:knownDevices = @{}
    $script:deviceNames = @{}
    $script:devInfo = @{ $wifi=@{}; $usb=@{} }
    $fixture = @{
        Command=@{ Stdout="${header}$wifi`tdevice`r`n$usb`tdevice`r`n" }
        Identities=@{ $wifi=@{ Stdout='PHONE-ONE' }; $usb=@{ Stdout='PHONE-ONE' } }
        Casts=[Collections.ArrayList]::new()
    }
    $lv = [pscustomobject]@{ Items=[Collections.ArrayList]::new(); SelectedItems=@() }
    $lv | Add-Member ScriptMethod BeginUpdate {}
    $lv | Add-Member ScriptMethod EndUpdate {}
    $capNoDev = @{}
    $groupTip = 'Expand connections'
    $grpConn = [System.Windows.Forms.ListViewGroup]::new('Connected')
    $state = @{ Active=@(); Groups=@(); Expanded=@{}; SnapshotReady=$false; Rebuilding=$false }
    foreach ($name in @('btnConnect','btnCast','btnStop','btnAll','btnDisc','btnDefault','btnRename','btnForget','btnAuto')) {
        Set-Variable -Name $name -Value @{ Enabled=$false; Text='' }
    }
    function Get-FriendlyName { return 'Same model' }
    function Get-SessionView { @{ Serials=@($fixture.LocalProcesses); Mirroring=@($fixture.LocalProcesses); Background=@() } }
    function Test-AutoConnectExcluded { return $false }
    function Start-Scrcpy { param([Alias('Options')]$Arguments) [void]$fixture.Casts.Add($Arguments) }

    & $refresh
    Check ($lv.Items.Count -eq 1 -and $lv.Items[0].Tag.GroupKey -and $lv.Items[0].SubItems[2].Text -ceq 'USB / Wi-Fi') 'Verified connections were not collapsed under one phone'
    & $clickAll
    Check ($fixture.Casts.Count -eq 1 -and $fixture.Casts[0][1] -ceq $usb) 'Cast all did not prefer USB over an automatic Wi-Fi selection'
    $fixture.Casts.Clear()

    $lv.SelectedItems = @($lv.Items[0])
    & $toggleGroup $lv.Items[0]
    Check ($lv.Items.Count -eq 3 -and $lv.Items[0].Selected) 'Expanding did not show both connections or preserve group selection'
    $wirelessRow = $lv.Items | Where-Object { $_.Tag.Serial -ceq $wifi }
    $lv.SelectedItems = @($wirelessRow)
    & $selectConnection
    & $clickAll
    Check ($fixture.Casts.Count -eq 1 -and $fixture.Casts[0][1] -ceq $wifi) 'Cast all ignored the manually selected Wi-Fi row'
    Check (($lv.Items | Where-Object { $_.Tag.Serial -ceq $wifi }).Selected) 'A refresh lost the expanded state or selected connection'

    $fixture.Casts.Clear()
    $fixture.LocalProcesses = @($usb)
    & $clickAll
    Check ($fixture.Casts.Count -eq 0 -and -not $btnAll.Enabled -and $lv.Items[0].SubItems[2].Text.Contains('USB ▶ 投屏中')) 'Cast all did not skip a phone already casting on its other connection'

    $fixture.Identities[$wifi] = @{ Stdout='PHONE-TWO' }
    & $clickAll
    Check ($fixture.Casts.Count -eq 1 -and $fixture.Casts[0][1] -ceq $wifi -and $lv.Items.Count -eq 2) 'A reused wireless address or identical model name caused an incorrect merge'

    foreach ($command in @(@{ Stdout='unknown' }, @{ Stdout='PHONE-ONE'; TimedOut=$true })) {
        $fixture.Identities[$wifi] = $command
        $fixture.Identities[$usb] = @{ Stdout=$command.Stdout }
        & $refresh
        Check ($lv.Items.Count -eq 2 -and @($lv.Items | Where-Object { $_.Tag.GroupKey }).Count -eq 0) 'Unavailable identity was treated as proof that connections share a phone'
    }
    $ambiguous = @(Get-DeviceConnectionGroups @($usb, 'phone-two-usb', $wifi) @{
        $usb='PHONE-ONE'; 'phone-two-usb'='PHONE-ONE'; $wifi='PHONE-ONE'
    })
    Check ($ambiguous.Count -eq 3) 'A duplicated hardware serial on multiple USB devices grouped an ambiguous wireless connection'
}

& {
    $resClick = Get-ClickAction 'btnCapRes'
    foreach ($varName in 'defaults','performancePresets') {
        $assignment = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.VariablePath.UserPath -eq $varName }, $true)
        . ([scriptblock]::Create($assignment.Extent.Text))
    }
    $resMenu = [pscustomobject]@{ Items=[Collections.ArrayList]::new() }
    $resMenu | Add-Member ScriptMethod Show {}
    $btnCapRes = @{}
    $settings = @{ maxSize=1496; maxFps=0; bitRate=0; videoCodec=''; videoBuffer=50 }
    $syncCapsules = { $fixture.Synced = $settings.maxSize }
    $script:mainFlow = @{ Busy=$false }
    $fixture = @{ Hint='' }
    $script:showTempHint = { param($Text) $fixture.Hint = $Text }
    function Save-Settings { $fixture.Saved = $true }
    & $resClick
    Check ($resMenu.Items[5].Checked -and !$resMenu.Items[0].Checked) 'Unlimited legacy FPS shown as balanced'
    $settings.videoCodec = 'h265'
    $settings.encoderCodec = 'h265'
    $settings.videoEncoder = 'c2.test.hevc'
    $item1280 = $resMenu.Items | Where-Object { $_.Text -like '*1280*' } | Select-Object -First 1
    Check ($null -ne $item1280) 'Resolution menu did not include 1280 px option'
    $item1280.PerformClick()
    Check ($settings.maxSize -eq 1280 -and $fixture.Synced -eq 1280 -and $fixture.Saved) 'Resolution menu click did not save and sync maxSize'
    Check ($settings.maxFps -eq 60 -and $settings.bitRate -eq 4 -and !$settings.videoCodec -and !$settings.videoEncoder -and $settings.videoBuffer -eq 50) 'Preset did not apply compatible video options'
    Check ($fixture.Hint -like '*流畅*') 'Missing preset hint'
    $resMenu.Items[0].PerformClick()
    & $resClick
    Check ($resMenu.Items[0].Checked -and $settings.maxFps -eq 60 -and $settings.maxSize -eq 1496 -and !$settings.bitRate) 'Balanced preset did not restore 60 fps'
}

& {
    $menuClick = Get-ClickAction 'btnDevName'
    $devMenu = [pscustomobject]@{ Items=[Collections.ArrayList]::new() }
    $devMenu | Add-Member ScriptMethod Show {}
    $btnDevName = @{}
    $openDevices = {}
    $settings = @{ defaultDevice='' }
    $script:uiState = @{ OnlineDevices=@('192.0.2.10:5555', '192.0.2.20:5555', 'usb-unique'); SelectedSerial='192.0.2.10:5555' }
    function Get-FriendlyName {
        param($Serial, [switch]$CachedOnly)
        if ($Serial -eq 'usb-unique') { return 'Other phone' }
        return 'Shared phone'
    }
    & $menuClick
    Check ($devMenu.Items[0].Text.EndsWith(' · 192.0.2.10:5555') -and $devMenu.Items[1].Text.EndsWith(' · 192.0.2.20:5555')) 'Duplicate device menu items were not disambiguated by serial'
    Check (-not $devMenu.Items[2].Text.Contains('usb-unique')) 'Unique device menu item needlessly included its serial'
    function Test-ProcessExited { return $false }
    $scrcpyProcs = @(
        @{ Serial='192.0.2.10:5555'; Proc=@{ HasExited=$false }; Rec=$true; MirrorWindow=@{} },
        @{ Serial='usb-unique'; Proc=@{ HasExited=$false }; Rec=$false; MirrorWindow=@{ Closed=$false } }
    )
    & $menuClick
    Check ($devMenu.Items[0].Text.EndsWith(' · 录屏中') -and $devMenu.Items[2].Text.EndsWith(' · 投屏中')) 'Device menu did not show active recording/mirroring suffixes'
    $scrcpyProcs = @()
}

& {
    $friendlyDef = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-FriendlyName'
    }, $true)
    . ([scriptblock]::Create($friendlyDef.Extent.Text))
    $wifi = '192.0.2.20:5555'
    $usb = 'phone-one-usb'
    $script:deviceNames = [ordered]@{}
    $script:knownDevices = [ordered]@{ $wifi = $wifi }
    $script:devInfo = @{
        $wifi = @{ Ver=14; Text='Android 14 · Pixel 8' }
        $usb  = @{ Ver=14; Text='Android 14 · Pixel 8' }
    }
    Check ((Get-FriendlyName $wifi -CachedOnly) -ceq 'Pixel 8') 'Get-FriendlyName did not fall back to model when knownDevices held raw address'

    $renderDevices = Get-Action $deviceManager 'renderDevices'
    $updateButtons = Get-Action $deviceManager 'updateButtons'
    $grpConn = [System.Windows.Forms.ListViewGroup]::new('Connected')
    $grpKnown = [System.Windows.Forms.ListViewGroup]::new('Known')
    $lv = [System.Windows.Forms.ListView]::new()
    $lv.View = 'Details'
    $lv.MultiSelect = $true
    [void]$lv.Groups.Add($grpConn)
    [void]$lv.Groups.Add($grpKnown)
    [void]$lv.Handle
    $capNoDev = @{}
    $noDeviceHint = 'empty device list'
    $groupTip = 'Expand connections'
    foreach ($name in @('btnConnect','btnCast','btnStop','btnAll','btnDisc','btnDefault','btnRename','btnForget','btnAuto')) {
        Set-Variable -Name $name -Value @{ Enabled=$false; Text='' }
    }
    function Get-SessionView { @{ Serials=@($fixture.LocalProcesses); Mirroring=@($fixture.LocalProcesses); Background=@() } }
    function Test-AutoConnectExcluded { return $false }
    $settings = @{ defaultDevice=$wifi }
    $script:knownDevices = [ordered]@{}
    $script:devInfo[$wifi] = @{}
    $fixture = @{ LocalProcesses=@() }
    $state = @{
        Active=@()
        Groups=@(@{ Key='phone:PHONE-ONE'; Connections=@($wifi, $usb) })
        Expanded=[Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::Ordinal)
        SnapshotReady=$true
        Rebuilding=$false
    }
    & $renderDevices
    Check ($lv.Items[0].Text.Contains('Pixel 8') -and $lv.Items[0].Text.EndsWith('★默认')) 'Collapsed group row did not show model name or default marker'
    Check ($lv.Items[0].SubItems[1].Text -ceq '2 条连接') 'Collapsed group row did not show connection count'

    $other = 'phone-two-usb'
    $state.Groups += @{ Key="adb:$other"; Connections=@($other) }
    $fixture.LocalProcesses = @($other)
    & $renderDevices
    $lv.Items[1].Selected = $true
    Check ($lv.Items[1].SubItems[2].Text.Contains('投屏中')) 'Device redraw did not show a newly active local session'
    & $updateButtons
    Check ($btnStop.Enabled -and -not $btnCast.Enabled) 'Actions did not reflect the active local session'
    $fixture.LocalProcesses = @()
    function Show-InputDialog { 'Renamed phone' }
    function Save-Settings {}
    & (Get-ClickAction 'btnRename')
    Check ($lv.Items[1].Text.Contains('Renamed phone') -and -not $lv.Items[1].SubItems[2].Text.Contains('投屏中')) 'Rename redraw kept the ended local session'
    Check ($lv.Items[1].Selected -and $btnCast.Enabled -and -not $btnStop.Enabled) 'Rename redraw did not restore cast availability'

    $toggleGroup = Get-Action $deviceManager 'toggleGroup'
    $keyDown = $deviceManager.Find({ param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_KeyDown' -and
        $node.Expression.VariablePath.UserPath -ceq 'lv'
    }, $true).Arguments[0].ScriptBlock.GetScriptBlock()
    $lv.Items[0].Focused = $true
    $groupKey = $lv.FocusedItem.Tag.GroupKey
    foreach ($key in @('Right', 'Left')) {
        $eventArgs = [System.Windows.Forms.KeyEventArgs]::new([System.Windows.Forms.Keys]$key)
        & $keyDown $lv $eventArgs
        Check ($eventArgs.SuppressKeyPress -and $state.Expanded.ContainsKey($groupKey) -eq ($key -eq 'Right')) "Group did not respond to $key"
        Check ($lv.FocusedItem.Tag.GroupKey -ceq $groupKey -and -not $lv.FocusedItem.Selected -and
            $lv.SelectedItems.Count -eq 1 -and $lv.SelectedItems[0].Tag.Serial -ceq $other) "Group focus or connection selection changed after $key"
    }

    $state.SnapshotReady = $false
    & $renderDevices
    Check ($lv.Items[0].ForeColor -eq $cMuted -and $capNoDev.Visible -and $capNoDev.Text.Contains('连接状态待确认')) 'Degraded renderDevices did not dim rows or keep pending-status hint'

    $state.SnapshotReady = $true
    $state.Groups = @()
    & $renderDevices
    Check ($lv.Items.Count -eq 1 -and $lv.Items[0].ForeColor -eq $cMuted) 'Empty device list row did not use muted color'

    $lv.Dispose()

    $script:uiState = @{ SelectedSerial=$wifi; PreferredSerials=@($wifi, $usb) }
    Remove-PreferredDeviceConnection $wifi
    Check (($script:uiState.PreferredSerials -join '|') -ceq $usb) 'Remove-PreferredDeviceConnection did not remove only the specified serial'

    $fixture = @{
        Command=@{ Stdout="${header}$wifi`tdevice`r`n$usb`tdevice`r`n" }
        Identities=@{ $wifi=@{ Cancelled=$true }; $usb=@{ Stdout='PHONE-ONE' } }
    }
    $scan = Invoke-DeviceScan -AdbPath $adb -Candidates @() -ConnectAlways $false -InfoCache $script:devInfo -Control @{ Cancelled=$false } -IncludeIdentity $true
    Check ($scan.Cancelled -and -not $scan.Success) 'Cancelled identity probe did not mark scan as cancelled'

    $permText = "${header}usb-a`tno permissions`r`nusb-b`tno permissions (missing udev rules)`r`nusb-c`tno permissions;`r`n"
    Check ((Get-AdbDeviceState 'usb-a' -DeviceText $permText -FromText) -ceq 'no permissions') 'Get-AdbDeviceState failed on bare no permissions'
    Check ((Get-AdbDeviceState 'usb-b' -DeviceText $permText -FromText) -ceq 'no permissions') 'Get-AdbDeviceState failed on no permissions with reason'
    Check ((Get-AdbDeviceState 'usb-c' -DeviceText $permText -FromText) -ceq 'no permissions') 'Get-AdbDeviceState failed on no permissions with trailing semicolon'

    $syncDeviceCard = Get-Action $ast 'syncDeviceCard'
    $syncLiveSession = {}; $syncFindPhoneButton = {}; $layoutMainBody = {}
    $script:uiState = @{ SelectedSerial=''; PreferredSerials=@(); OnlineDevices=@() }
    $btnDevices = @{}; $lblFooterMeta = @{}; $lblCardMeta = @{}; $pnlGuide = @{}
    $cAmber = [Drawing.Color]::DarkOrange; $cAmberBg = [Drawing.Color]::LightYellow; $cAmberBorder = [Drawing.Color]::Gold
    foreach ($name in 'pnlDevTop','btnDevName','btnCastHero','btnWirelessHero') {
        $control = [pscustomobject]@{ Cursor=$null; CardData=@{}; Height=20 }
        $control | Add-Member ScriptMethod Invalidate {}
        Set-Variable -Name $name -Value $control
    }
    & $syncDeviceCard @{ Success=$true; Devices=@(); UnavailableStates=@('no permissions') }
    Check ($script:uiState.DotColor -eq $cAmber -and $script:uiState.DevTitle -ceq '无设备访问权限' -and $script:uiState.PillText -ceq '无权限' -and $pnlGuide.Visible) 'Main card did not show no permissions guidance'
    $lblHint = @{}
    & $syncDeviceCard @{ Success=$true; Devices=@($wifi) }
    Check ($lblHint.Text -ceq '投屏窗口按 Ctrl+Shift+F8 可用电脑输入法打字') 'Footer hint did not switch to input shortcut when connected'
    & $syncDeviceCard @{ Success=$true; Devices=@() }
    Check ($lblHint.Text -ceq '首次连接请在手机点「允许 USB 调试」') 'Footer hint did not reset when disconnected'
}

& {
    function Update-ProcessLifecycle {}
    function Test-ProcessExited { return $false }
    function Invoke-MainFlow { $fixture.StopAll = $true }
    $script:phoneRing = @{ Finished=$false }
    $fixture = @{}
    $requestStopPhoneRing = { $fixture.StopRing = $true }
    $scrcpyProcs = @(@{ Proc=@{ Id=42 }; MirrorWindow=@{ Closed=$true } })
    $quickStop = Get-ClickAction 'btnQuickStop'
    & $quickStop
    Check ($fixture.StopRing -and -not $fixture.StopAll) 'Ring-only stop tried to stop a stale mirror first'
    $scrcpyProcs[0].MirrorWindow.Closed = $false
    & $quickStop
    Check $fixture.StopAll 'Quick stop ignored a visible mirror'
}

'PASS device query status regression on PowerShell ' + $PSVersionTable.PSVersion
