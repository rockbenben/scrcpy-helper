. (Join-Path $PSScriptRoot 'file-manager-test-support.ps1')
. (Get-TestFolderPicker)
$download = [scriptblock]::Create((Get-FileManagerAction 'doDownload'))
$dlg = @{ Visible=$true; IsDisposed=$false }
$state = @{ Serial='fixture'; Path='/sdcard' }
$lblInfo = @{}; $cmbDev = @{ Enabled=$true }
$progState = @{ Bar=[Windows.Forms.ProgressBar]::new(); Pct=[Windows.Forms.Label]::new() }
$cGreen = [Drawing.Color]::Green; $cRed = [Drawing.Color]::Red
$fixture = @{ Prompts=0; Errors=0; Transfers=0; Late=$false }
$lv = @{ SelectedItems=@([pscustomobject]@{ Tag=@{ Name='album'; Path='/sdcard/album'; IsDir=$true; IsLink=$false; Size='0' } }) }
function New-TestFolderDialog {
    $dialog = [pscustomobject]@{ SelectedPath=$selected; Description=''; ShowNewFolderButton=$false }
    $dialog | Add-Member ScriptMethod ShowDialog { param($owner) return [Windows.Forms.DialogResult]::OK }
    $dialog | Add-Member ScriptMethod Dispose {}
    return $dialog
}
function Fm-ListDir {
    return @{ Ok=$true; Hidden=0; Items=@(
        @{ Name='late.txt'; Path='/sdcard/album/late.txt'; IsDir=$false; IsLink=$false },
        @{ Name='extra.txt'; Path='/sdcard/album/extra.txt'; IsDir=$false; IsLink=$false }
    ) }
}
function Fm-ConfirmOverwrite {
    param($Owner, $Action, $Names, $Where)
    $fixture.Prompts++
    Check ($Names.Count -eq 1 -and [IO.Path]::GetFileName($Names[0]) -eq 'late.txt') 'Confirmation must name the conflicting child only'
    return 'skip'
}
function Show-ResultDialog {
    param($Owner, $Title, $Heading, $Body, $Detail)
    $fixture.Errors++; $fixture.Detail=$Detail
    return 'ok'
}
function Invoke-FmTask {
    param($Owner, $Work, $Inputs, $Functions)
    $Control = @{ Cancelled=$false }
    return (& $Work)
}
function Fm-Transfer {
    param($Argv, $dlg, $status, $tip, $prog, $WorkingDirectory)
    $fixture.Transfers++
    if ($fixture.Late) { [IO.File]::WriteAllText((Join-Path $selected 'album/late.txt'), 'local') }
    if ($fixture.LateDirectory) { [void][IO.Directory]::CreateDirectory((Join-Path $selected 'album/late.txt')) }
    $stage = Join-Path $WorkingDirectory $Argv[-1]
    [void][IO.Directory]::CreateDirectory($stage)
    [IO.File]::WriteAllText((Join-Path $stage 'late.txt'), 'remote-late')
    [IO.File]::WriteAllText((Join-Path $stage 'extra.txt'), 'remote-extra')
    return @{ Ok=$true; Aborted=$false; Detail='' }
}
foreach ($case in @('initial-child-conflict', 'late-child-conflict')) {
    $selected = Join-Path $root $case
    [void][IO.Directory]::CreateDirectory((Join-Path $selected 'album'))
    $fixture.Prompts=0; $fixture.Errors=0; $fixture.Transfers=0
    $fixture.Late = $case -eq 'late-child-conflict'
    if (-not $fixture.Late) { [IO.File]::WriteAllText((Join-Path $selected 'album/late.txt'), 'local') }
    & $download
    Check ($fixture.Prompts -eq 1 -and $fixture.Errors -eq 0) "Unexpected confirmation or error: $case"
    Check ([IO.File]::ReadAllText((Join-Path $selected 'album/late.txt')) -eq 'local') 'Skipped file changed'
    Check ([IO.File]::ReadAllText((Join-Path $selected 'album/extra.txt')) -eq 'remote-extra') 'Nonconflicting sibling not saved'
    Check (@(Get-ChildItem -LiteralPath $selected -Filter '__scrcpy_pull_*' -Force).Count -eq 0) 'Stage leaked'
}
$fixture.Late=$false
foreach ($case in @('file-at-folder', 'incompatible-child', 'late-incompatible-child')) {
    $selected=Join-Path $root $case
    [void][IO.Directory]::CreateDirectory($selected)
    $album=Join-Path $selected 'album'
    $fixture.Prompts=0; $fixture.Errors=0; $fixture.Transfers=0
    $fixture.LateDirectory = $case -eq 'late-incompatible-child'
    if ($case -eq 'file-at-folder') {
        $conflict=$album
        [IO.File]::WriteAllText($album, 'original')
    } else {
        $conflict=Join-Path $album 'late.txt'
        [void][IO.Directory]::CreateDirectory($album)
        if (-not $fixture.LateDirectory) { [void][IO.Directory]::CreateDirectory($conflict) }
    }
    & $download
    Check ($fixture.Errors -eq 1 -and $fixture.Prompts -eq 0 -and $fixture.Detail.Contains($conflict)) "Incompatible item was not reported separately from overwritable files: $case"
    if ($case -eq 'file-at-folder') {
        Check ($fixture.Transfers -eq 0 -and [IO.File]::ReadAllText($album) -ceq 'original') 'A file at a folder destination was transferred or changed'
    } else {
        Check ([IO.Directory]::Exists($conflict) -and [IO.File]::ReadAllText((Join-Path $album 'extra.txt')) -ceq 'remote-extra') "Merge did not preserve the incompatible child and save its sibling: $case"
    }
}
$fixture.LateDirectory=$false
$outside = Join-Path $root 'outside'
[void][IO.Directory]::CreateDirectory($outside)
[IO.File]::WriteAllText((Join-Path $outside 'sentinel.txt'), 'original')
$selected = Join-Path $root 'unrelated-link'
[void][IO.Directory]::CreateDirectory((Join-Path $selected 'album'))
[void](New-Item -ItemType Junction -Path (Join-Path $selected 'album/unrelated') -Target $outside)
$fixture.Prompts=0; $fixture.Errors=0; $fixture.Transfers=0; $fixture.Late=$false
& $download
Check ($fixture.Transfers -eq 1 -and $fixture.Errors -eq 0 -and $fixture.Prompts -eq 0) 'Unrelated link blocked merge'
Check ([IO.File]::ReadAllText((Join-Path $selected 'album/extra.txt')) -eq 'remote-extra') 'Merge missing output'
Check ([IO.File]::ReadAllText((Join-Path $outside 'sentinel.txt')) -eq 'original' -and @(Get-ChildItem -LiteralPath $outside).Count -eq 1) 'Outside directory changed'
$selected = Join-Path $root 'matched-link'
[void][IO.Directory]::CreateDirectory((Join-Path $selected 'album'))
[void](New-Item -ItemType Junction -Path (Join-Path $selected 'album/extra.txt') -Target $outside)
$fixture.Errors=0; $fixture.Transfers=0
& $download
Check ($fixture.Transfers -eq 0 -and $fixture.Errors -eq 1) 'Link on write path was accepted'
# Skipping a whole conflicting subdirectory must leave its files intact while copying siblings.
$from = Join-Path $root 'skip-directory-source'
$to = Join-Path $root 'skip-directory-destination'
foreach ($path in @((Join-Path $from 'ignored'), (Join-Path $to 'ignored'))) { [void][IO.Directory]::CreateDirectory($path) }
[IO.File]::WriteAllText((Join-Path $from 'ignored/child.txt'), 'new')
[IO.File]::WriteAllText((Join-Path $to 'ignored/child.txt'), 'old')
[IO.File]::WriteAllText((Join-Path $from 'sibling.txt'), 'sibling')
$approved = @{}; $approved[[IO.Path]::GetFullPath($to)] = $true
$skipped = @{}; $skipped[[IO.Path]::GetFullPath((Join-Path $to 'ignored'))] = $true
Check (Move-FmPulledItem $from $to $approved $null $skipped) 'Skipped directory blocked sibling'
Check ([IO.File]::ReadAllText((Join-Path $to 'ignored/child.txt')) -eq 'old') 'Skipped subtree changed'
Check ([IO.File]::ReadAllText((Join-Path $to 'sibling.txt')) -eq 'sibling') 'Sibling missing after directory skip'
function Fm-ListDir {
    param($Owner, $Serial, $Path)
    $entries = if ($Path.EndsWith('/sub')) {
        @(@{ Name='leaf.txt'; Path=($Path+'/leaf.txt'); IsDir=$false; IsLink=$false })
    } else { @(@{ Name='sub'; Path=($Path+'/sub'); IsDir=$true; IsLink=$false }) }
    return @{ Ok=$true; Hidden=0; Items=$entries }
}
$manifest = @(Assert-FmRemoteTree $dlg 'fixture' '/sdcard/album')
Check ($manifest.Count -eq 2 -and $manifest[0].Relative -eq 'sub' -and $manifest[0].IsDir -and $manifest[1].Relative -eq 'sub/leaf.txt' -and -not $manifest[1].IsDir) 'Nested remote manifest lost paths or types'
'PASS file manager merge regression on PowerShell ' + $PSVersionTable.PSVersion
