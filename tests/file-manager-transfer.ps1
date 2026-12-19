. (Join-Path $PSScriptRoot 'file-manager-test-support.ps1')
. (Get-TestFolderPicker)
$download = [scriptblock]::Create((Get-FileManagerAction 'doDownload'))
$upload = [scriptblock]::Create((Get-FileManagerAction 'doUpload'))
$dlg = @{ Visible=$true; IsDisposed=$false }
$state = @{ Serial='fixture'; Path='/sdcard' }
$lblInfo = @{}; $cmbDev = @{ Enabled=$true }; $refresh = {}
$progState = @{ Bar=[Windows.Forms.ProgressBar]::new(); Pct=[Windows.Forms.Label]::new() }
$settings = @{ lastDownloadDir=$root }
$cGreen = [Drawing.Color]::Green; $cRed = [Drawing.Color]::Red
$fixture = @{}
function Reset-Fixture([string]$Name) {
    $fixture.Clear()
    $fixture.Batches=0
    $fixture.Prompts=0; $fixture.Errors=0; $fixture.Transfers=0; $fixture.Checks=0; $fixture.Snapshots=0
    $fixture.Choices=@('overwrite'); $fixture.Remote=@{}; $fixture.Closed=$false
    $fixture.Confirmations=[Collections.ArrayList]::new()
    $fixture.Writes=[Collections.ArrayList]::new()
    $fixture.Sessions=0; $fixture.Steps=[Collections.ArrayList]::new()
    $fixture.Authorized=@{}
    $dlg.Visible=$true; $dlg.IsDisposed=$false
    $state.Serial='fixture'; $state.Path='/sdcard'; $cmbDev.Enabled=$true
    $path = Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory($path)
    return $path
}
function New-TestFolderDialog {
    $dialog = [pscustomobject]@{ SelectedPath=$selected; Description=''; ShowNewFolderButton=$false }
    $dialog | Add-Member ScriptMethod ShowDialog {
        param($owner)
        $fixture.InitialFolder = $this.SelectedPath
        if ($fixture.CancelFolder) { return [Windows.Forms.DialogResult]::Cancel }
        if ($fixture.ChangeSelection) { $state.Serial = 'other'; $lv.SelectedItems = @() }
        $this.SelectedPath = $selected
        return [Windows.Forms.DialogResult]::OK
    }
    $dialog | Add-Member ScriptMethod Dispose { $fixture.FolderDisposed = $true }
    return $dialog
}
function Show-ResultDialog {
    param($Owner, $Action, $Heading, $Message, $Detail)
    Check (-not $dlg.IsDisposed) 'Result popup attempted after close'
    $fixture.Errors++
    $fixture.LastDetail=$Detail
    return 'ok'
}
function Fm-ConfirmOverwrite {
    param($Owner, $Action, $Names, $Where)
    Check (-not $dlg.IsDisposed) 'Confirmation attempted after close'
    $index = [Math]::Min($fixture.Prompts, ($fixture.Choices.Count - 1))
    $fixture.Prompts++
    $fixture.LastNames = @($Names)
    [void]$fixture.Confirmations.Add(@($Names))
    if ($Action -eq '上传' -and $fixture.Choices[$index] -eq 'overwrite') {
        foreach ($name in $Names) { $fixture.Authorized[$name]=$true }
    }
    return $fixture.Choices[$index]
}
function Invoke-FmTask {
    param($Owner, $Work, $Inputs, $Functions)
    if ($Inputs.Paths.Count) { $fixture.Snapshots++ }
    $shouldClose = ($fixture.ClosePhase -eq 'snapshot' -and $Inputs.ContainsKey('Paths')) -or
                   ($fixture.ClosePhase -eq 'conflicts' -and $Inputs.From -and -not $Inputs.ContainsKey('To')) -or
                   ($fixture.ClosePhase -eq 'copy' -and $Inputs.ContainsKey('To'))
    if ($Owner -and $shouldClose -and -not $fixture.Closed) {
        $fixture.Closed=$true; $dlg.IsDisposed=$true; $dlg.Visible=$false
        return [pscustomobject]@{ Ok=$false; Cancelled=$true }
    }
    # Injecting after the last confirmation verifies the writer's independent protection.
    if ($fixture.RaceOnCommit -and $Inputs.ContainsKey('To') -and $Inputs.To.EndsWith('b.txt')) {
        [IO.File]::WriteAllText($Inputs.To, 'race-original')
    }
    $Control = @{ Cancelled=$false }
    return (& $Work)
}
function Fm-Transfer {
    param($Argv, $dlg, $status, $tip, $prog, $WorkingDirectory)
    $fixture.Transfers++
    Check ($Argv[0] -ceq '-s' -and $Argv[1] -ceq 'fixture') 'Transfer reread the active device after the request started'
    Check (-not $cmbDev.Enabled -and $prog.Bar.Visible) 'Transfer did not lock the device or show progress'
    if ($Argv[2] -eq 'push') {
        $expectedTarget = $fixture.Stage + '/' + [IO.Path]::GetFileName($Argv[3])
        if ($Argv[4] -ceq ($fixture.Stage + '/.fm.tar')) {
            $fixture.Temp = $Argv[3]
            Check ((Get-Item $fixture.Temp).Length -gt 0) 'Missing upload archive'
            $expectedTarget = $fixture.Stage + '/.fm.tar'
        }
        Check ($Argv[4] -ceq $expectedTarget) 'ADB push must explicitly name the staged file or folder'
        foreach ($latePath in $fixture.UploadLate) { $fixture.Remote[$latePath]='FM_FILE' }
        if ($fixture.CloseDuringPush) {
            $fixture.Closed=$true; $dlg.IsDisposed=$true; $dlg.Visible=$false
            return @{ Ok=$false; Aborted=$true; Detail='' }
        }
        return @{ Ok=$true; Aborted=$false; Detail='' }
    }
    if ($fixture.InjectLate -and $fixture.Transfers -eq 1) {
        [IO.File]::WriteAllText((Join-Path $physical 'b.txt'), 'late-original')
    }
    if ($fixture.PullError) { return @{ Ok=$false; Aborted=$false; Detail=$fixture.PullError } }
    [IO.File]::WriteAllText((Join-Path $WorkingDirectory $Argv[-1]), 'new-' + [IO.Path]::GetFileName($Argv[-2]))
    if ($fixture.ClosePhase -eq 'transfer') {
        $fixture.Closed=$true; $dlg.IsDisposed=$true; $dlg.Visible=$false
        return @{ Ok=$false; Aborted=$true; Detail='' }
    }
    return @{ Ok=$true; Aborted=$false; Detail='1 file pulled' }
}
$files = @(
    [pscustomobject]@{ Tag=@{ Name='a.txt'; Path='/sdcard/a.txt'; IsDir=$false; IsLink=$false; Size='8' } },
    [pscustomobject]@{ Tag=@{ Name='b.txt'; Path='/sdcard/b.txt'; IsDir=$false; IsLink=$false; Size='8' } }
)
$selected = Reset-Fixture 'cancel-folder'
$lv = @{ SelectedItems=$files }
$fixture.CancelFolder = $true
& $download
Check ($fixture.InitialFolder -eq $root -and $fixture.FolderDisposed -and $settings.lastDownloadDir -eq $root -and
    $fixture.Checks -eq 0 -and $fixture.Transfers -eq 0) 'Cancelling the folder chooser changed settings or started the request'
foreach ($case in @('new', 'overwrite', 'skip', 'cancel', 'late-yes', 'late-skip', 'late-cancel', 'race', 'linked-root')) {
    $physical = Reset-Fixture $case
    $selected = $physical
    if ($case -eq 'linked-root') {
        $selected = Join-Path $root 'chosen-link'
        [void](New-Item -ItemType Junction -Path $selected -Target $physical)
    }
    if ($case -notin @('new', 'race', 'linked-root')) { [IO.File]::WriteAllText((Join-Path $physical 'a.txt'), 'old-a') }
    $fixture.InjectLate = $case.StartsWith('late-')
    $fixture.ChangeSelection = $case -eq 'new'
    $fixture.RaceOnCommit = ($case -eq 'race')
    if ($case -eq 'skip') { $fixture.Choices=@('skip') }
    if ($case -eq 'cancel') { $fixture.Choices=@('cancel') }
    if ($case -eq 'late-skip') { $fixture.Choices=@('overwrite', 'skip') }
    if ($case -eq 'late-cancel') { $fixture.Choices=@('overwrite', 'cancel') }
    $lv = @{ SelectedItems=$files }
    & $download
    Check ($settings.lastDownloadDir -eq $selected -and $cmbDev.Enabled -and -not $progState.Bar.Visible) 'Download did not remember the folder or clear its busy state'
    Check ($fixture.Snapshots -eq 1) 'The initial conflict check should use one background task for the entire selection'
    $a = Join-Path $physical 'a.txt'; $b = Join-Path $physical 'b.txt'
    if ($case -eq 'cancel') {
        Check ($fixture.Transfers -eq 0 -and [IO.File]::ReadAllText($a) -eq 'old-a') 'Cancel changed an existing file'
    } elseif ($case -eq 'skip') {
        Check ($fixture.Transfers -eq 1 -and [IO.File]::ReadAllText($a) -eq 'old-a' -and [IO.File]::ReadAllText($b) -eq 'new-b.txt') 'Skip prevented other downloads'
    } elseif ($case -in @('late-skip', 'late-cancel')) {
        Check ($fixture.Prompts -eq 2 -and [IO.File]::ReadAllText($a) -eq 'new-a.txt' -and [IO.File]::ReadAllText($b) -eq 'late-original') 'Late target inherited unrelated authorization'
    } elseif ($case -eq 'race') {
        Check ($fixture.Errors -eq 1 -and [IO.File]::ReadAllText($b) -eq 'race-original') 'Writer overwrote an unapproved target'
    } else {
        Check ($fixture.Errors -eq 0 -and [IO.File]::ReadAllText($a) -eq 'new-a.txt' -and [IO.File]::ReadAllText($b) -eq 'new-b.txt') "Download failed: $case"
    }
    if ($fixture.InjectLate) {
        Check ($fixture.Prompts -eq 2 -and $fixture.LastNames.Count -eq 1 -and [IO.Path]::GetFileName($fixture.LastNames[0]) -eq 'b.txt') 'Reconfirmation did not name the new target'
    }
    Check (@(Get-ChildItem -LiteralPath $physical -Filter '__scrcpy_pull_*' -Force).Count -eq 0) 'Download left staging files'
    "PASS download $case"
}
foreach ($case in @('locked-target', 'directory-at-file', 'pull-error')) {
    $selected = Reset-Fixture $case
    $lv = @{ SelectedItems=$files }
    $target = Join-Path $selected 'a.txt'
    $lock = $null
    try {
        if ($case -eq 'locked-target') {
            [IO.File]::WriteAllText($target, 'original')
            $lock = [IO.File]::Open($target, 'Open', 'Read', 'None')
        } elseif ($case -eq 'directory-at-file') {
            [void][IO.Directory]::CreateDirectory($target)
            [IO.File]::WriteAllText((Join-Path $target 'keep.txt'), 'original')
        } else { $fixture.PullError = 'adb: device offline' }
        & $download
    } finally { if ($lock) { $lock.Dispose() } }
    Check ($fixture.Errors -eq 1 -and @(Get-ChildItem -LiteralPath $selected -Filter '__scrcpy_pull_*').Count -eq 0) "Missing failure report or staging file leaked: $case"
    if ($case -eq 'pull-error') {
        Check ($fixture.LastDetail.Contains($fixture.PullError)) 'ADB transfer error was lost'
        continue
    }
    Check ($fixture.LastDetail.Contains($target) -and -not $fixture.LastDetail.Contains('1 file pulled')) "Local failure showed ADB success or omitted the destination: $case"
    Check ([IO.File]::ReadAllText((Join-Path $selected 'b.txt')) -ceq 'new-b.txt') "Local failure blocked a sibling: $case"
    if ($case -eq 'locked-target') {
        Check ($fixture.LastDetail.Contains('占用') -and [IO.File]::ReadAllText($target) -ceq 'original') 'File sharing violation was hidden or damaged the original'
    } else {
        Check ($fixture.Prompts -eq 0 -and $fixture.Transfers -eq 1 -and [IO.File]::ReadAllText((Join-Path $target 'keep.txt')) -ceq 'original') 'Directory at a file destination prompted for overwrite or was transferred'
    }
}
$invalid = [pscustomobject]@{ Tag=@{ Name='bad?.txt'; Path='/sdcard/bad?.txt'; IsDir=$false } }
function Fm-ListDir {
    return @{ Ok=$true; Items=@(@{ Name='NUL.txt'; IsDir=$false; IsLink=$false }); Hidden=0 }
}
foreach ($case in @('mixed-names', 'invalid-child', 'all-invalid', 'case-collision')) {
    $selected = Reset-Fixture $case
    $physical = $selected
    $lv = @{ SelectedItems = switch ($case) {
        'mixed-names' { $invalid; $files[1] }
        'invalid-child' { [pscustomobject]@{ Tag=@{ Name='folder'; Path='/sdcard/folder'; IsDir=$true } }; $files[1] }
        'all-invalid' { $invalid }
        'case-collision' { $files[0]; [pscustomobject]@{ Tag=@{ Name='A.txt'; Path='/sdcard/A.txt'; IsDir=$false } } }
    } }
    & $download
    Check ($fixture.Errors -eq 1) "The rejected names were not reported: $case"
    if ($case -in @('mixed-names', 'all-invalid')) { Check ($fixture.LastDetail.Contains('bad?.txt')) 'Missing skipped filename in download details' }
    if ($case -eq 'invalid-child') { Check ($fixture.LastDetail.Contains('folder') -and $fixture.LastDetail.Contains('NUL.txt')) 'Missing skipped folder or invalid child in download details' }
    if ($case -in @('mixed-names', 'invalid-child')) {
        Check ($fixture.Transfers -eq 1 -and [IO.File]::ReadAllText((Join-Path $selected 'b.txt')) -ceq 'new-b.txt') 'An unsupported name blocked a valid sibling'
    } else {
        Check ($fixture.Transfers -eq 0 -and @(Get-ChildItem -LiteralPath $selected -Force).Count -eq 0) "Rejected batch wrote files: $case"
    }
}
foreach ($phase in @('snapshot', 'transfer', 'conflicts', 'copy')) {
    $physical = Reset-Fixture ('close-' + $phase)
    $selected=$physical; $fixture.ClosePhase=$phase; $lv=@{ SelectedItems=$files }
    & $download
    $expected = if ($phase -eq 'snapshot') { 0 } else { 1 }
    Check ($fixture.Closed -and $fixture.Transfers -eq $expected -and $fixture.Errors -eq 0) "Close did not stop $phase"
    Check (@(Get-ChildItem -LiteralPath $physical -Force).Count -eq 0) 'Close committed data or leaked staging files'
    "PASS download close during $phase"
}
# 在有 Git for Windows 的环境验证真正的 shell 和双向管道，模拟应答无法发现缓冲或编码问题。
& {
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if (!$git) { return }
    $adb = Join-Path (Split-Path (Split-Path $git.Source)) 'bin\sh.exe'
    if (!(Test-Path -LiteralPath $adb)) { return }
    function Get-FmShellArgs($Serial, $Command) { return @('-c', $Command) }
    $base = (Reset-Fixture 'commit-pipe').Replace('\','/')
    $stage = "$base/stage"
    [void][IO.Directory]::CreateDirectory("$stage/album")
    $name = "album/ 测试 '01' `$(false).txt"
    [IO.File]::WriteAllText("$stage/$name", 'new')
    [IO.File]::WriteAllText("$stage/album/conflict", 'approved')
    $session = Start-FmUploadSession $dlg 'fixture' $base $stage
    try {
        Check ((Invoke-FmUploadStep $session $dlg 1 D 'album') -ceq '1 FM_OK') 'Directory creation failed'
        Check ((Invoke-FmUploadStep $session $dlg 2 N $name) -ceq '2 FM_OK') 'Literal path creation failed'
        Check ([IO.File]::ReadAllText("$base/$name") -ceq 'new') 'Wrong UTF-8 file contents'
        [IO.File]::WriteAllText("$base/album/conflict", 'original')
        Check ((Invoke-FmUploadStep $session $dlg 3 N 'album/conflict') -ceq '3 FM_FILE') 'Late conflict missing'
        Check ([IO.File]::ReadAllText("$base/album/conflict") -ceq 'original') 'Overwrote without approval'
        Check ((Invoke-FmUploadStep $session $dlg 4 O 'album/conflict') -ceq '4 FM_OK') 'Approved overwrite failed'
        Check ([IO.File]::ReadAllText("$base/album/conflict") -ceq 'approved') 'Approved contents missing'
        Check ((Invoke-FmUploadStep $session $dlg 5 D 'album/empty') -ceq '5 FM_OK') 'Empty folder omitted by push'
        Check ([IO.Directory]::Exists("$base/album/empty")) 'Empty folder not created'
        Check ((Invoke-FmUploadStep $session $dlg 6 N 'album/missing') -ceq '6 FM_FAIL') 'Missing source accepted'
    } finally { Stop-FmUploadSession $session }
    foreach ($op in 'X','C') {
        $session = Start-FmUploadSession $dlg 'fixture' $base $stage
        try {
            if ($op -eq 'X') {
                Check ((Invoke-FmUploadStep $session $dlg 1 X 'fresh') -ceq '1 FM_OK') 'Exclusive mkdir failed'
                Check ((Invoke-FmUploadStep $session $dlg 2 X 'fresh') -ceq '2 FM_FAIL') 'Exclusive mkdir merged an existing directory'
            } else {
                [IO.File]::WriteAllText("$stage/album/first", 'first')
                Check ((Invoke-FmUploadStep $session $dlg 1 C 'album/first') -ceq '1 FM_OK') 'Exclusive create failed'
                [IO.File]::WriteAllText("$stage/album/first", 'second')
                Check ((Invoke-FmUploadStep $session $dlg 2 C 'album/first') -ceq '2 FM_FAIL') 'Exclusive create overwrote a file'
                Check ([IO.File]::ReadAllText("$base/album/first") -ceq 'first') 'Existing file modified'
            }
        } finally { Stop-FmUploadSession $session }
    }
    'PASS upload shell protocol and UTF-8 pipe'
}
function Test-FixtureUploadClose($Serial) {
    $fixture.Checks++
    Check ($Serial -ceq 'fixture') 'Upload checks did not use the request device'
    if ($fixture.ChangeSelection) { $state.Serial = 'other'; $state.Path = '/other' }
    if ($fixture.CloseAt -eq $fixture.Checks) {
        $fixture.Closed=$true; $dlg.IsDisposed=$true; $dlg.Visible=$false
        return $true
    }
    return $false
}
function Fm-Shell {
    param($Serial, $Command, $Owner)
    if (Test-FixtureUploadClose $Serial) { return @() }
    if ($Command -match "^mkdir '(/sdcard/\.scrcpy-upload-[0-9a-f]{32})' && echo FM_OK$") {
        $fixture.Stage = $Matches[1]
        return 'FM_OK'
    }
    throw "Unexpected upload command: $Command"
}
function Start-FmUploadSession($Owner, $Serial, $Base, $Stage) {
    Check ($Serial -ceq 'fixture' -and $Base -ceq '/sdcard') 'Commit lost request device or directory'
    Check (!$fixture.Active -and $Stage -and $Stage -ceq $fixture.Stage) 'Wrong upload stage'
    $fixture.Sessions++
    $fixture.Active=@{ Base=$Base }
    return $fixture.Active
}
function Invoke-FmUploadStep($Session, $Owner, $Id, $Action, $Path) {
    [void]$fixture.Steps.Add("$Action $Path")
    Check ($Session -eq $fixture.Active -and !$Owner.IsDisposed) 'Commit outside active session'
    if ($null -ne $Session.LastId) { Check ($Id -eq $Session.LastId + 1) 'Repeated or missing commit ID' }
    $Session.LastId=$Id
    $target=$Session.Base + '/' + $Path
    if ($Action -cin 'X','C' -and $fixture.Remote[$target]) { return "$Id FM_FAIL" }
    if ($Action -cin 'D','X') {
        Check (!$fixture.Remote[$target] -or $fixture.Remote[$target] -eq 'FM_DIR') 'Directory replaced a file'
        $fixture.Remote[$target]='FM_DIR'
        return "$Id FM_OK"
    }
    Check ($Action -cin @('O','N','C')) 'Unknown commit action'
    Check ($Action -cne 'O' -or $fixture.Authorized.ContainsKey($Path)) 'Overwrite without path-specific approval'
    if ($fixture.Remote[$target] -eq 'FM_FILE' -and $Action -ceq 'N') { return "$Id FM_FILE" }
    Check ($fixture.Writes -cnotcontains $target) 'Replayed a completed upload'
    [void]$fixture.Writes.Add($target)
    $fixture.Remote[$target]='FM_FILE'
    if ($fixture.Writes.Count -eq 1) {
        switch ($fixture.CommitFault) {
            'wrong-id' { return "$($Id + 1) FM_OK" }
            'eof' { return $null }
            'unexpected' { return "$Id FM_UNKNOWN" }
            'close' { $dlg.IsDisposed=$true; $dlg.Visible=$false; $fixture.Closed=$true }
        }
    }
    return "$Id FM_OK"
}
function Stop-FmUploadSession($Session) {
    Check ($Session -eq $fixture.Active) 'Stopped a different upload session'
    $fixture.Active=$null
}
function Invoke-FmShell {
    param($Owner, $Serial, $Command)
    if ($Owner) {
        if ($Command.Contains('FM_CREATED')) {
            $fixture.Whole++
            Check ($fixture.Whole -eq 1 -and $fixture.Digest -and $Command.Contains($fixture.Digest)) 'Unverified archive or replay'
            switch ($fixture.WholeMode) {
                'success' { return @{ Ok=$true; Lines=@('FM_CREATED') } }
                'unsupported' { return @{ Ok=$true; Lines=@('FM_SERIAL') } }
                'cancel' { return @{ Cancelled=$true } }
                'ambiguous' { return @{ Ok=$true; Lines=@('FM_CREATED','FM_SERIAL') } }
                'failure' { return @{ Ok=$false; Lines=@('FM_SERIAL') } }
                default { throw 'Unexpected whole directory commit' }
            }
        }
        if ($Command.Contains('FM_PACKED')) {
            Check ($fixture.Temp -and $Command.Contains((Get-FileHash $fixture.Temp).Hash.ToLowerInvariant())) 'Unbound archive verification'
            $fixture.Digest = (Get-FileHash $fixture.Temp).Hash.ToLowerInvariant()
            switch ($fixture.PackMode) {
                'unsupported' { return @{ Ok=$true; Lines=@('FM_DIRECT') } }
                'failed' { return @{ Ok=$false; Lines=@('FM_PACKED') } }
                'ambiguous' { return @{ Ok=$true; Lines=@('FM_PACKED','FM_DIRECT') } }
                'cancelled' { return @{ Ok=$false; Cancelled=$true } }
                default { return @{ Ok=$true; Lines=@('FM_PACKED') } }
            }
        }
        $fixture.Batches++
        if (Test-FixtureUploadClose $Serial) { return @{ Ok=$false; Cancelled=$true } }
        Check ($Command.Contains("'/sdcard'")) 'Preflight lost the request directory'
        Check ([Text.Encoding]::UTF8.GetByteCount($Command) -lt 16384) 'Preflight exceeded the byte budget'
        $probes = [regex]::Matches($Command, "p (\d+) '([^']+)'")
        Check ($probes.Count -gt 0 -and $Command.EndsWith("echo FM_DONE $($probes.Count)")) 'Missing batch probes or count'
        $lines = @(foreach ($probe in $probes) {
            $target = '/sdcard/' + $probe.Groups[2].Value
            $type = $fixture.Remote[$target]
            if (-not $type) { $type = 'FM_NEW' }
            if ($type -eq 'FM_LINK') { $type = 'FM_FAIL' }
            "$($probe.Groups[1].Value) $type"
        })
        $lines += "FM_DONE $($probes.Count)"
        switch ($fixture.Fault) {
            'duplicate' { $lines[1] = $lines[0] }
            'reordered' { $lines[1], $lines[2] = $lines[2], $lines[1] }
            'unknown' { $lines[1] = '1 FM_OTHER' }
            'missing-row' { $lines = $lines[1..($lines.Count-1)] }
            'missing-end' { $lines = $lines[0..($lines.Count-2)] }
            'wrong-count' { $lines[-1] = 'FM_DONE 0' }
            'extra' { $lines += 'FM_DONE 0' }
        }
        $diagnostic = if ($fixture.Fault -eq 'stderr') { 'permission denied' } else { '' }
        return @{ Ok=($fixture.Fault -ne 'failed'); Lines=($lines + ''); Err=$diagnostic }
    }
    Check (!$fixture.Active) 'Staging cleanup raced a live upload session'
    Check ($null -eq $Owner -and $Command -ceq ('rm -rf ' + (Fm-ShQuote $fixture.Stage))) 'Cleanup must target only the owned staging directory'
    $fixture.Stage=$null
    return @{ Ok=$true }
}
# Inspect the actual archive bytes, including independent payloads for hard links.
$album = Join-Path $root 'packed'
[void][IO.Directory]::CreateDirectory($album)
foreach ($n in 1..31) { [IO.File]::WriteAllText("$album/$n.txt", "data$n") }
[void](New-Item -ItemType HardLink -Path "$album/32.txt" -Target "$album/1.txt")
[IO.File]::WriteAllText("$album/skip.txt", 'private')
$plan = @{ Local=$album; Name='packed'; Entries=@(Get-FmUploadTree (Get-Item $album) 'packed' @{}) }
[IO.File]::WriteAllText("$album/unlisted.txt", 'late')
$archive = Join-Path $root 'test.tar'
[IO.File]::WriteAllBytes($archive, @())
$skip = @{'packed/skip.txt'=$true}
$digest = New-FmUploadPack $plan $skip $archive @{}
Check ($digest -eq (Get-FileHash $archive).Hash) 'Archive checksum mismatch'
$raw = [IO.File]::ReadAllBytes($archive)
$contents = @{}
for ($offset=0; $raw[$offset]; $offset+=512 + [int](512*[Math]::Ceiling($len/512))) {
    $name = [Text.Encoding]::UTF8.GetString($raw,$offset,100).TrimEnd([char]0)
    $len = [Convert]::ToInt32([Text.Encoding]::ASCII.GetString($raw,$offset+124,11),8)
    Check ($raw[$offset+156] -eq 48) 'Non-regular tar member'
    $contents[$name] = [Text.Encoding]::UTF8.GetString($raw,$offset+512,$len)
}
Check ($contents.Count -eq 33 -and $contents['.fm-check'] -and !$contents['./packed/skip.txt'] -and !$contents['./packed/unlisted.txt']) 'Archive did not respect snapshot or skip'
foreach ($n in 1..32) {
    $expectedData = if ($n -eq 32) { 'data1' } else { "data$n" }
    Check ($contents["./packed/$n.txt"] -ceq $expectedData) 'Missing file or hard link payload'
}
$skip['packed/1.txt']=$true
Check ($null -eq (New-FmUploadPack $plan $skip $archive @{})) '31 pending files should use direct push'
$plan.Entries[1].Relative = 'packed/../bad'
$blocked = $false
try { New-FmUploadPack $plan @{} $archive @{} } catch { $blocked = $true }
Check $blocked 'Unsafe member accepted'
foreach ($mode in 'ok','unsupported','failed','cancelled','ambiguous','close') {
    $null = Reset-Fixture "pack-$mode"
    $fixture.Remote['/sdcard/packed']='FM_DIR'
    $fixture.PackMode=$mode
    $fixture.CloseDuringPush=($mode -eq 'close')
    & $upload @($album)
    Check ($fixture.Temp -and !(Test-Path -LiteralPath $fixture.Temp) -and !$fixture.Stage) "Pack cleanup failed: $mode"
    Check ($fixture.Transfers -eq (1+[int]($mode -eq 'unsupported'))) "Unexpected pack retry: $mode"
    if ($mode -in 'ok','unsupported') {
        Check ($fixture.Sessions -eq 1 -and $fixture.Writes.Count -eq 34 -and !$fixture.Errors) "Pack commit failed: $mode"
    } else {
        Check (!$fixture.Sessions -and !$fixture.Writes.Count -and $fixture.Errors -eq [int]($mode -in 'failed','ambiguous')) "Pack failure entered commit: $mode"
    }
    Write-Host "PASS upload pack $mode"
}
foreach ($mode in 'success','unsupported','cancel','ambiguous','failure','nested') {
    $null = Reset-Fixture "whole-$mode"
    $fixture.WholeMode=$mode
    $fixture.Whole=0
    if ($mode -eq 'nested') { [void][IO.Directory]::CreateDirectory("$album/empty") }
    & $upload @($album)
    Check ($fixture.Whole -eq [int]($mode -ne 'nested') -and !$fixture.Prompts -and !$fixture.Stage) "Wrong whole commit route: $mode"
    Check ($fixture.Errors -eq [int]($mode -in 'failure','ambiguous')) "Wrong whole commit status: $mode"
    if ($mode -in 'unsupported','nested') {
        Check ($fixture.Sessions -eq 1 -and $fixture.Writes.Count -eq 34 -and $fixture.Steps[0] -eq 'X packed') 'Missing exclusive fallback'
    } else { Check (!$fixture.Sessions) 'Unexpected replay after directory commit' }
    "PASS whole directory $mode"
}
$local = Join-Path $root '照片 01.txt'; [IO.File]::WriteAllText($local, 'fixture')
$folder = Join-Path $root 'upload-folder'; [void][IO.Directory]::CreateDirectory($folder)
[void][IO.Directory]::CreateDirectory((Join-Path $folder 'nested'))
foreach ($name in @('nested/child.txt', 'new.txt', 'late.txt')) {
    [IO.File]::WriteAllText((Join-Path $folder $name), 'fixture')
}
foreach ($case in @('new-file', 'overwrite-file', 'skip-file', 'cancel-file', 'new-folder', 'merge-folder', 'merge-skip', 'merge-late-skip', 'merge-late-yes', 'link-file', 'nested-link', 'close-first-check', 'close-second-check', 'close-during-push')) {
    $null = Reset-Fixture ('upload-' + $case)
    $fixture.ChangeSelection = $case -eq 'new-file'
    $path = if ($case -match 'folder|^merge-|nested-link|close-second-check') { $folder } else { $local }
    $remote = Fm-ChildPath '/sdcard' ([IO.Path]::GetFileName($path))
    $conflict = "$remote/nested/child.txt"
    $late = "$remote/late.txt"
    if ($case -in @('overwrite-file', 'skip-file', 'cancel-file')) { $fixture.Remote[$remote]='FM_FILE' }
    if ($case -match '^merge-|nested-link|close-second-check') {
        $fixture.Remote[$remote]='FM_DIR'
        $fixture.Remote["$remote/nested"]='FM_DIR'
    }
    if ($case -match '^merge-') { $fixture.Remote[$conflict]='FM_FILE' }
    if ($case -eq 'link-file') { $fixture.Remote[$remote]='FM_LINK' }
    if ($case -eq 'nested-link') { $fixture.Remote[$conflict]='FM_LINK' }
    if ($case -in @('skip-file','merge-skip')) { $fixture.Choices=@('skip') }
    if ($case -eq 'cancel-file') { $fixture.Choices=@('cancel') }
    if ($case -match '^merge-late-') {
        $fixture.UploadLate=$late
        $fixture.Choices=@('overwrite', $(if ($case -eq 'merge-late-skip') { 'skip' } else { 'overwrite' }))
    }
    if ($case -eq 'close-first-check') { $fixture.CloseAt=1 }
    if ($case -eq 'close-second-check') { $fixture.CloseAt=2 }
    if ($case -eq 'close-during-push') { $fixture.CloseDuringPush=$true }
    & $upload @($path)
    $expected = if ($case -match '^merge-|^new-|overwrite-file|close-during-push') { 1 } else { 0 }
    Check ($fixture.Transfers -eq $expected) "Unexpected upload transfer: $case"
    Check (-not $fixture.Stage) 'Upload leaked its staging directory'
    if ($case -eq 'new-file') {
        Check ($fixture.Errors -eq 0 -and $fixture.Writes -ccontains '/sdcard/照片 01.txt') 'Upload lost the original Unicode filename'
    }
    if ($case.StartsWith('close-')) {
        Check ($fixture.Errors -eq 0 -and $fixture.Closed -and $fixture.Writes.Count -eq 0) 'Upload continued or showed a result popup after close'
    }
    if ($case -match '^merge-') {
        Check ($fixture.Batches -eq 1) 'Small folder should use one preflight request'
        Check ($fixture.Errors -eq 0 -and $fixture.Confirmations[0].Count -eq 1 -and $fixture.Confirmations[0][0] -ceq 'upload-folder/nested/child.txt') 'Initial authorization must name the conflicting child only'
        Check ($fixture.Writes -contains "$remote/new.txt") 'Upload lost the nonconflicting sibling'
        Check (($fixture.Writes -contains $conflict) -eq ($case -ne 'merge-skip')) 'Upload did not honor the initial decision'
        if ($case -match '^merge-late-') {
            Check ($fixture.Prompts -eq 2 -and $fixture.Confirmations[1].Count -eq 1 -and $fixture.Confirmations[1][0] -ceq 'upload-folder/late.txt') 'Late child inherited authorization for a sibling'
            Check (($fixture.Writes -contains $late) -eq ($case -eq 'merge-late-yes')) 'Upload did not honor the late decision'
        }
    }
    "PASS upload $case"
}
foreach ($case in 'skip-all','skip-with-empty','skip-mixed') {
    $null = Reset-Fixture $case
    $fixture.Choices=@('skip')
    foreach ($dir in 'upload-folder','upload-folder/nested') { $fixture.Remote["/sdcard/$dir"]='FM_DIR' }
    foreach ($leaf in 'nested/child.txt','new.txt','late.txt') { $fixture.Remote["/sdcard/upload-folder/$leaf"]='FM_FILE' }
    $paths = @($folder)
    if ($case -eq 'skip-with-empty') {
        [void][IO.Directory]::CreateDirectory((Join-Path $folder 'nested/空目录'))
    }
    if ($case -eq 'skip-mixed') {
        $fixture.Remote['/sdcard/upload-folder/nested/空目录']='FM_DIR'
        $paths += $local
    }
    & $upload $paths
    Check (!$fixture.Errors -and $fixture.Prompts -eq 1 -and $fixture.LastNames.Count -eq 3) "Unexpected skip confirmation: $case"
    Check ($fixture.Transfers -eq [int]($case -eq 'skip-mixed')) "Skipped files reached push: $case"
    Check ($fixture.Writes.Count -eq [int]($case -eq 'skip-mixed') -and !$fixture.Stage -and !$fixture.Active) "Unexpected writes or leaked stage: $case"
    if ($case -eq 'skip-all') {
        Check ($fixture.Checks -eq 1 -and !$fixture.Sessions -and $lblInfo.Text -like '*已跳过*') 'All skipped still staged or reported success'
    } elseif ($case -eq 'skip-with-empty') {
        Check ($fixture.Remote['/sdcard/upload-folder/nested/空目录'] -eq 'FM_DIR') 'Skipping files lost an empty directory'
    } else {
        Check ($fixture.Writes[0] -ceq '/sdcard/照片 01.txt') 'Skipping one plan suppressed another'
    }
    "PASS upload $case"
}
$flat = Join-Path $root 'flat'
[void][IO.Directory]::CreateDirectory($flat)
foreach ($name in 'a','b','c','d') { [IO.File]::WriteAllText((Join-Path $flat $name), 'fixture') }
foreach ($fault in 'wrong-id','eof','unexpected','close','late-cancel','late-mixed') {
    $null = Reset-Fixture ('commit-' + $fault)
    $fixture.Remote['/sdcard/flat']='FM_DIR'
    $fixture.CommitFault=$fault
    if ($fault -like 'late-*') {
        $fixture.UploadLate=@('/sdcard/flat/a','/sdcard/flat/b','/sdcard/flat/c','/sdcard/flat/d')
        $fixture.Choices=@('cancel')
        if ($fault -eq 'late-mixed') { $fixture.Choices=@('overwrite','skip','cancel') }
    }
    $cancel = $fault -like 'late-*' -or $fault -eq 'close'
    if ($cancel) { & $upload @($flat, $local) } else { & $upload @($flat) }
    Check (!$fixture.Stage -and !$fixture.Active) "Leaked session or staging after $fault"
    Check ($fixture.Sessions -eq 1 -and $fixture.Transfers -eq 1) "Started another plan after $fault"
    if ($fault -like 'late-*') {
        $mixed = $fault -eq 'late-mixed'
        $expectedPrompts = if ($mixed) { 3 } else { 1 }
        Check ($fixture.Prompts -eq $expectedPrompts -and $fixture.Errors -eq 0) "Late prompt count: $fault"
        Check ($fixture.Writes.Count -eq [int]$mixed) "Skipped or cancelled file was written: $fault"
        if ($mixed) {
            Check ($fixture.Writes[0] -ceq ('/sdcard/' + $fixture.Confirmations[0][0])) 'Late approval went to another path'
            Check ($fixture.Steps.Count -eq 5) 'Expected one directory, three conflicts and one approved retry'
        } else { Check ($fixture.Steps.Count -eq 2) 'Commit continued after cancellation' }
    } elseif ($fault -eq 'close') {
        Check ($fixture.Closed -and !$fixture.Errors -and $fixture.Writes.Count -eq 1 -and $fixture.Steps.Count -eq 2) 'Close did not stop commit'
    } else {
        Check ($fixture.Errors -eq 1 -and !$fixture.Prompts) "Uncertain write reported success: $fault"
        Check ($fixture.Writes.Count -eq 1 -and $fixture.Steps.Count -eq 2) "Continued or replayed uncertain write: $fault"
    }
    "PASS upload interrupted commit $fault"
}
foreach ($fault in @('duplicate','reordered','unknown','missing-row','missing-end','wrong-count','extra','failed','stderr','type-mismatch')) {
    $null = Reset-Fixture ('preflight-' + $fault)
    $fixture.Fault = $fault
    $fixture.Remote['/sdcard/upload-folder'] = 'FM_DIR'
    $fixture.Remote['/sdcard/upload-folder/nested'] = 'FM_DIR'
    $fixture.Remote['/sdcard/upload-folder/nested/child.txt'] = 'FM_FILE'
    if ($fault -eq 'type-mismatch') { $fixture.Remote['/sdcard/upload-folder/new.txt'] = 'FM_DIR' }
    & $upload @($folder)
    Check ($fixture.Errors -eq 1 -and $fixture.Prompts -eq 0) "Unsafe preflight reached confirmation: $fault"
    Check ($fixture.Transfers -eq 0 -and $fixture.Writes.Count -eq 0 -and -not $fixture.Stage) "Unsafe preflight reached transfer: $fault"
    "PASS upload rejects $fault"
}
# Keep the last conflict and the skipped subtree on opposite sides of a batch boundary.
$large = @(@{ Relative='album'; IsDir=$true })
foreach ($i in 1..400) {
    $large += @{ Relative="album/照片 文件夹 备份 $i.jpg"; IsDir=$false }
}
foreach ($case in @('existing','missing','close')) {
    $null = Reset-Fixture ('preflight-many-' + $case)
    if ($case -ne 'missing') {
        $fixture.Remote['/sdcard/album']='FM_DIR'
        $fixture.Remote['/sdcard/' + $large[1].Relative]='FM_FILE'
        $fixture.Remote['/sdcard/' + $large[-1].Relative]='FM_FILE'
    }
    if ($case -eq 'close') { $fixture.CloseAt=2 }
    $plan = Get-FmUploadConflicts $dlg 'fixture' '/sdcard' $large
    if ($case -eq 'close') {
        Check ($fixture.Closed -and $fixture.Batches -eq 2 -and $null -eq $plan) 'Closed preflight returned a partial plan'
    } elseif ($case -eq 'missing') {
        Check ($fixture.Batches -eq 1 -and !$plan.BadTarget -and !$plan.Conflicts.Count) 'Preflight probed descendants of a missing root in a later batch'
    } else {
        Check ($fixture.Batches -gt 1 -and !$plan.BadTarget -and $plan.Conflicts.Count -eq 2) 'Lost a batch of conflicts'
        Check ($plan.Conflicts[0] -ceq $large[1].Relative -and $plan.Conflicts[1] -ceq $large[-1].Relative) 'Conflicts lost their original paths'
    }
    "PASS upload multiple batches $case"
}
'PASS file manager transfer regressions on PowerShell ' + $PSVersionTable.PSVersion
