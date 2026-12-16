#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$checker = Join-Path $PSScriptRoot '..\scripts\Get-RepoMigrationReadiness.ps1'
$fixture = Join-Path ([IO.Path]::GetTempPath()) "gei-size-tests-$([Guid]::NewGuid().ToString('N'))"

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Invoke-TestGit {
    param([string[]]$GitArguments)
    & git -C $fixture @GitArguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Fixture Git command failed: $GitArguments" }
}

function Invoke-Scan {
    param([string]$ReportPath)
    $arguments = @('-NoProfile', '-File', $checker, '-RepositoryPath', $fixture, '-SizeOnly')
    if ($ReportPath) { $arguments += @('-ReportPath', $ReportPath) }
    $text = & pwsh @arguments 2>$null
    $code = $LASTEXITCODE
    [pscustomobject]@{
        Code = $code
        Report = $(if ($code -in @(0, 1)) { ($text -join "`n") | ConvertFrom-Json } else { $null })
    }
}

try {
    $null = New-Item -ItemType Directory -Path $fixture
    Invoke-TestGit @('init', '--initial-branch=main')
    Invoke-TestGit @('config', 'user.name', 'GEI Test')
    Invoke-TestGit @('config', 'user.email', 'gei-test@example.invalid')
    Invoke-TestGit @('-c', 'commit.gpgsign=false', 'commit', '--allow-empty', '-m', 'Empty tree')
    $clean = Invoke-Scan
    Assert-True ($clean.Code -eq 0) 'An empty tree with a real commit should be measurable.'
    Assert-True ($clean.Report.Measurements.TotalUniqueBlobBytes -eq 0) 'Clean baseline has no blobs.'
    Assert-True ($clean.Report.LfsSummary.Usage -eq 'NotChecked' -and $null -eq $clean.Report.LfsSummary.EntryCount) 'Skipped LFS checks do not claim no files.'
    Assert-True ($clean.Report.ChecksIncluded.Count -eq 4) 'Reduced reports list only the four selected check categories.'
    $mirror = Join-Path $fixture 'mirror.git'
    $fullText = & pwsh -NoProfile -File $checker -RepositoryPath $mirror -CloneFrom $fixture
    $fullCode = $LASTEXITCODE
    $full = ($fullText -join "`n") | ConvertFrom-Json
    Assert-True ($fullCode -in @(0, 2)) 'Full preflight returns success or explicit incomplete checks.'
    Assert-True ($full.SnapshotCreatedByThisRun) 'An explicitly requested fresh mirror is created.'
    Assert-True ($full.HealthChecks.Integrity.Status -eq 'Passed') 'Full Git integrity check runs on a mirror.'
    Assert-True ($full.HealthChecks.ObjectStorage.Status -eq 'Passed') 'Object storage is measured.'
    Assert-True ($full.HealthChecks.LfsInventory.Status -eq 'Passed') 'LFS history inventory runs on a mirror.'
    Assert-True ($full.LfsSummary.Usage -eq 'NoneFound' -and $full.LfsSummary.EntryCount -eq 0) 'Successful empty inventory explicitly reports no LFS files.'
    Assert-True ($full.LfsSummary.Message -eq 'No LFS-managed files found in scanned history.') 'Human-readable report states that no LFS-managed files were found.'
    Assert-True (($full.RequiredFollowUp -join "`n") -notmatch 'LFS') 'Usage inventory does not demand LFS content readiness checks.'
    Assert-True ($full.ChecksIncluded.Count -eq 8) 'Full reports enumerate all eight preflight check categories.'
    Assert-True (($full | ConvertTo-Json -Depth 8) -notmatch 'single-commit|single-push') 'Routine reports omit commit/push-size reminders.'
    Assert-True ($full.Measurements.BranchCount -eq 1 -and $full.Measurements.TagCount -eq 0 -and $full.Measurements.CommitCount -eq 1) 'Branch, tag and commit counts are exact.'
    if ($full.Tools.'git-sizer'.Status -ne 'Passed') {
        Assert-True ($fullCode -eq 2 -and $full.Status -eq 'Incomplete') 'Missing git-sizer cannot yield a clean preflight.'
        Assert-True (($full.HealthChecks.Sizer.Output -join "`n") -match 'Required tool not found') 'Missing dependency is explained.'
    }
    $null = & pwsh -NoProfile -File $checker -RepositoryPath $mirror -CloneFrom $fixture 2>$null
    Assert-True ($LASTEXITCODE -eq 2) 'Cloning cannot overwrite an existing destination.'
    $pointer = "version https://git-lfs.github.com/spec/v1`noid sha256:$('a' * 64)`nsize 2147483648`n"
    $blob = $pointer | & git --git-dir $mirror hash-object -w --stdin
    Assert-True ($LASTEXITCODE -eq 0) 'LFS pointer fixture blob created.'
    $tree = "100644 blob $blob`tasset.bin" | & git --git-dir $mirror mktree
    Assert-True ($LASTEXITCODE -eq 0) 'LFS pointer tree created.'
    $commit = & git --git-dir $mirror -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit-tree $tree -m 'Historical LFS pointer'
    Assert-True ($LASTEXITCODE -eq 0) 'LFS pointer commit created.'
    & git --git-dir $mirror update-ref refs/tags/lfs-history $commit
    Assert-True ($LASTEXITCODE -eq 0) 'Tag-only LFS history created.'
    $lfsText = & pwsh -NoProfile -File $checker -RepositoryPath $mirror
    Assert-True ($LASTEXITCODE -in @(0, 2)) 'Historical LFS inventory produces a structured assessment.'
    $lfsReport = ($lfsText -join "`n") | ConvertFrom-Json
    Assert-True (($lfsReport.HealthChecks.LfsInventory.Output -join "`n") -match 'asset.bin') 'LFS pointers reachable only through tags are inventoried even without actual LFS content.'
    Assert-True ($lfsReport.LfsSummary.Usage -eq 'Detected' -and $lfsReport.LfsSummary.EntryCount -eq 1) 'Detected LFS history has an explicit usage summary and entry count.'
    Remove-Item -LiteralPath $mirror -Recurse -Force

    $sizes = @(
        @{ Name = 'at-100.bin'; Size = [long](100MB) },
        @{ Name = 'over-100.bin'; Size = [long](100MB + 1) },
        @{ Name = 'at-400.bin'; Size = [long](400MB) }
    )
    foreach ($item in $sizes) {
        $file = [IO.File]::Create((Join-Path $fixture $item.Name))
        try { $file.SetLength($item.Size) } finally { $file.Dispose() }
    }
    Invoke-TestGit @('add', '--all')
    Invoke-TestGit @('-c', 'commit.gpgsign=false', 'commit', '-m', 'Boundary files')
    $warning = Invoke-Scan
    Assert-True ($warning.Code -eq 0 -and $warning.Report.Status -eq 'Warning') '400 MiB is allowed by GEI.'
    Assert-True ($warning.Report.LargeFiles.Count -eq 2) 'Exactly 100 MiB is not flagged; greater than 100 MiB is.'
    Assert-True ($warning.Report.Measurements.TotalUniqueBlobBytes -eq (600MB + 1)) 'Sum uses exact unique blob bytes.'
    Assert-True (@($warning.Report.LargeFiles | Where-Object Severity -eq 'Blocker').Count -eq 0) 'No blocker at 400 MiB.'

    $file = [IO.File]::Create((Join-Path $fixture 'over-400.bin'))
    try { $file.SetLength(400MB + 1) } finally { $file.Dispose() }
    Invoke-TestGit @('add', '--all')
    Invoke-TestGit @('-c', 'commit.gpgsign=false', 'commit', '-m', 'Over GEI limit')
    Invoke-TestGit @('tag', 'history-only')
    Invoke-TestGit @('reset', '--hard', 'HEAD~1')

    # update-ref bypasses Windows filesystem limits to exercise UTF-8 byte counting.
    $longRef = 'refs/tags/' + ([string][char]0x00E9 * 123)
    Assert-True ([Text.Encoding]::UTF8.GetByteCount($longRef) -eq 256) 'Fixture ref is 256 UTF-8 bytes.'
    Invoke-TestGit @('update-ref', $longRef, 'HEAD')
    $reportPath = Join-Path $fixture 'report.json'
    $blocked = Invoke-Scan $reportPath
    Assert-True ($blocked.Code -eq 1) 'A file reachable only through a tag still blocks migration.'
    Assert-True ($blocked.Report.LargeFiles.Count -eq 3) 'All historical oversized blobs found.'
    Assert-True ($blocked.Report.Measurements.TotalUniqueBlobBytes -eq (1000MB + 2)) 'Blob versions are counted once across refs.'
    Assert-True ($blocked.Report.OversizedRefs.Count -eq 1) 'Ref length is checked in UTF-8 bytes, not characters.'
    Assert-True ($blocked.Report.Measurements.CommitCount -eq 3) 'Tag-only historical commits are counted.'
    Assert-True ($blocked.Report.Measurements.TagCount -eq 2) 'Tags are counted separately from branches.'
    $saved = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
    Assert-True ($saved.Status -eq 'Blocked') 'JSON report persists measured blockers.'
    $repeat = Invoke-Scan $reportPath
    Assert-True ($repeat.Code -eq 2) 'Existing reports cannot be overwritten.'

    Invoke-TestGit @('rev-parse', 'HEAD')
    $headId = & git -C $fixture rev-parse HEAD
    Set-Content -LiteralPath (Join-Path $fixture '.git\shallow') -Value $headId
    $shallow = Invoke-Scan
    Assert-True ($shallow.Code -eq 2) 'Shallow history must fail explicitly.'
    Remove-Item -LiteralPath (Join-Path $fixture '.git\shallow')
    Invoke-TestGit @('config', 'remote.origin.promisor', 'true')
    $partial = Invoke-Scan
    Assert-True ($partial.Code -eq 2) 'Partial clones must fail explicitly.'

    Write-Host 'PASS: mirror creation and overwrite protection, full integrity/storage/LFS commands, historical LFS pointers, missing-tool handling, branch/tag/commit counts, size boundaries, tag-only blobs, UTF-8 refs, JSON, shallow/partial rejection.'
}
finally {
    if (Test-Path -LiteralPath $fixture) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
