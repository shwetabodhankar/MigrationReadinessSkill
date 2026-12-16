#requires -Version 7.0
<#
.SYNOPSIS
Checks repository integrity, health, inventory, and documented GEI size limits.
.DESCRIPTION
Reads all objects reachable from local refs, including historical file versions.
Optionally creates a new mirror with -CloneFrom. Never fetches into an existing
repository or rewrites history. git-sizer and Git LFS are required for full checks.
Use -InstallMissingTools to authorize missing Windows tool downloads into the
user-local cache. Does not change PATH, Git configuration, or LFS hooks.
Exit codes: 0 = selected checks passed; 1 = blocker; 2 = error/incomplete.
Exit 0 is not a complete migration-readiness approval.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$RepositoryPath,
    [string]$ReportPath,
    [string]$CloneFrom,
    [switch]$SizeOnly,
    [switch]$InstallMissingTools
)

$ErrorActionPreference = 'Stop'
$objectListPath = $null

function Invoke-RepositoryGit {
    param([string[]]$GitArguments)
    $result = & git --no-replace-objects @script:gitLocationArguments @GitArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Git command failed (exit $LASTEXITCODE): git $($GitArguments -join ' ')"
    }
    return $result
}

function Invoke-PreflightCommand {
    param([string]$Tool, [string[]]$Arguments)
    if (-not (Get-Command $Tool -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{
            Status = 'Incomplete'; ExitCode = $null
            Output = @("Required tool not found: $Tool. Install it and rerun.")
        }
    }
    $stderrPath = [IO.Path]::GetTempFileName()
    Push-Location -LiteralPath $script:repository
    $previousGitDir = $env:GIT_DIR
    try {
        if ($SizeOnly -and $InstallMissingTools) {
            throw '-SizeOnly does not use external tools; omit -InstallMissingTools.'
        }
        if ($InstallMissingTools -and -not $IsWindows) {
            throw '-InstallMissingTools currently supports Windows only.'
        }
        $env:GIT_DIR = $script:absoluteGitDir
        $stdout = @(& $Tool @Arguments 2>$stderrPath | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
        $stderr = @(Get-Content -LiteralPath $stderrPath)
        [pscustomobject]@{
            Status = $(if ($code -eq 0) { 'Passed' } else { 'Incomplete' })
            ExitCode = $code
            Output = @($stdout) + @($stderr)
            StandardOutput = $stdout
            StandardError = $stderr
        }
    }
    finally {
        $env:GIT_DIR = $previousGitDir
        Pop-Location
        Remove-Item -LiteralPath $stderrPath -ErrorAction Stop
    }
}

try {
    if ($ReportPath -and (Test-Path -LiteralPath $ReportPath)) {
        throw "Report already exists; choose a new path: $ReportPath"
    }
    if ($CloneFrom) {
        if (Test-Path -LiteralPath $RepositoryPath) {
            throw 'Mirror destination already exists. Choose a new directory; existing repositories are never updated.'
        }
        # Network credentials must come from Git's credential manager, not URLs.
        if ($CloneFrom -match '^[a-zA-Z][a-zA-Z0-9+.-]*://') {
            $sourceUri = [Uri]$CloneFrom
            if ($sourceUri.Scheme -ne 'https' -or $sourceUri.UserInfo -or $sourceUri.Query -or $sourceUri.Fragment) {
                throw 'Use an HTTPS URL without embedded credentials, query, or fragment, or a local source path.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $CloneFrom -PathType Container)) {
            throw 'CloneFrom must be a local repository directory or a credential-free HTTPS URL.'
        }
        & git clone --mirror -- $CloneFrom $RepositoryPath | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw 'Mirror clone failed. Inspect the destination before retrying; it is not automatically deleted.'
        }
    }
    $repository = (Resolve-Path -LiteralPath $RepositoryPath).ProviderPath
    $gitLocationArguments = @('-C', $repository)
    if ((Test-Path -LiteralPath (Join-Path $repository 'HEAD') -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $repository 'objects') -PathType Container)) {
        $gitLocationArguments = @('--git-dir', $repository)
    }

    $null = Invoke-RepositoryGit @('rev-parse', '--git-dir')
    $absoluteGitDir = Invoke-RepositoryGit @('rev-parse', '--absolute-git-dir')
    if ((Invoke-RepositoryGit @('rev-parse', '--is-shallow-repository')) -ne 'false') {
        throw 'Shallow repository: use a complete clone or mirror before scanning.'
    }
    $promisorConfig = & git --no-replace-objects @gitLocationArguments config --get-regexp '^remote\..*\.promisor$'
    if ($LASTEXITCODE -notin @(0, 1)) {
        throw 'Could not check partial-clone configuration.'
    }
    if ($promisorConfig -match '\s+true$') {
        throw 'Partial/promisor clone: use a complete clone or mirror before scanning.'
    }
    $partialClone = & git --no-replace-objects @gitLocationArguments config --get extensions.partialClone
    if ($LASTEXITCODE -notin @(0, 1)) {
        throw 'Could not check partial-clone extension.'
    }
    if ($partialClone) {
        throw 'Partial clone extension found: use a complete clone or mirror.'
    }
    $graftsPath = Invoke-RepositoryGit @('rev-parse', '--git-path', 'info/grafts')
    if (-not [IO.Path]::IsPathRooted($graftsPath)) {
        $graftsPath = Join-Path $repository $graftsPath
    }
    if (Test-Path -LiteralPath $graftsPath) {
        throw 'Legacy grafts found: scan an unmodified complete mirror instead.'
    }

    $health = [ordered]@{}
    $tools = [ordered]@{}
    if (-not $SizeOnly) {
        . (Join-Path $PSScriptRoot 'PortableTools.ps1')
        foreach ($name in @('git-sizer', 'git-lfs')) {
            $tools[$name] = Resolve-PreflightTool -Name $name -InstallMissingTools:$InstallMissingTools
        }
        $health.Integrity = Invoke-PreflightCommand 'git' (@('--no-replace-objects') + $gitLocationArguments + @('fsck', '--full'))
        $health.Sizer = if ($tools['git-sizer'].Status -eq 'Passed') {
            Invoke-PreflightCommand $tools['git-sizer'].Path @('--verbose')
        } else {
            [pscustomobject]@{ Status = 'Incomplete'; ExitCode = $null; Output = @($tools['git-sizer'].Message) }
        }
        $health.ObjectStorage = Invoke-PreflightCommand 'git' ($gitLocationArguments + @('count-objects', '-vH'))
        $health.LfsInventory = if ($tools['git-lfs'].Status -eq 'Passed') {
            Invoke-PreflightCommand $tools['git-lfs'].Path @('ls-files', '--all')
        } else {
            [pscustomobject]@{ Status = 'Incomplete'; ExitCode = $null; Output = @($tools['git-lfs'].Message) }
        }
    }
    $incomplete = @($health.Values | Where-Object Status -ne 'Passed').Count -gt 0
    $lfsSummary = if ($SizeOnly) {
        [pscustomobject]@{
            Usage = 'NotChecked'; EntryCount = $null
            Message = 'LFS inventory was skipped in SizeOnly mode.'
        }
    } elseif ($health.LfsInventory.Status -ne 'Passed') {
        [pscustomobject]@{
            Usage = 'Unknown'; EntryCount = $null
            Message = 'LFS inventory could not be completed; usage is unknown.'
        }
    } else {
        $lfsEntries = @($health.LfsInventory.StandardOutput | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        [pscustomobject]@{
            Usage = $(if ($lfsEntries.Count) { 'Detected' } else { 'NoneFound' })
            EntryCount = $lfsEntries.Count
            Message = $(if ($lfsEntries.Count) {
                "LFS-managed files found in scanned history ($($lfsEntries.Count) inventory entries)."
            } else {
                'No LFS-managed files found in scanned history.'
            })
        }
    }

    $refs = @(Invoke-RepositoryGit @('for-each-ref', '--format=%(refname)'))
    $branchCount = @($refs | Where-Object { $_.StartsWith('refs/heads/') }).Count
    $tagCount = @($refs | Where-Object { $_.StartsWith('refs/tags/') }).Count
    $remoteTrackingCount = @($refs | Where-Object { $_.StartsWith('refs/remotes/') }).Count
    [long]$commitCount = Invoke-RepositoryGit @('rev-list', '--all', '--count')
    $longRefs = @(
        foreach ($ref in $refs) {
            $bytes = [Text.Encoding]::UTF8.GetByteCount($ref)
            if ($bytes -gt 255) {
                [pscustomobject]@{ Ref = $ref; Utf8Bytes = $bytes }
            }
        }
    )
    $largeFiles = [Collections.Generic.List[object]]::new()
    [long]$totalBlobBytes = 0
    [long]$blobCount = 0
    [long]$objectCount = 0
    [long]$largestBlobBytes = 0

    # Stage only object identifiers and representative paths; never file contents.
    $objectListPath = [IO.Path]::GetTempFileName()
    & git --no-replace-objects @gitLocationArguments rev-list --objects --all |
        Set-Content -LiteralPath $objectListPath -Encoding utf8NoBOM
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not enumerate reachable history.'
    }

    Get-Content -LiteralPath $objectListPath |
        & git --no-replace-objects @gitLocationArguments cat-file '--batch-check=%(objectname) %(objecttype) %(objectsize) %(rest)' |
        ForEach-Object {
            if ($_ -notmatch '^([0-9a-f]+) (blob|tree|commit|tag) ([0-9]+)(?: (.*))?$') {
                throw "Unexpected or missing Git object in scan: $_"
            }
            $objectCount++
            if ($Matches[2] -eq 'blob') {
                $oid = $Matches[1]
                [long]$size = $Matches[3]
                $objectPath = $Matches[4]
                $blobCount++
                $totalBlobBytes += $size
                $largestBlobBytes = [Math]::Max($largestBlobBytes, $size)
                if ($size -gt 100MB) {
                    $largeFiles.Add([pscustomobject]@{
                        ObjectId = $oid
                        RepresentativePath = $objectPath
                        Bytes = $size
                        MiB = [Math]::Round($size / 1MB, 3)
                        Severity = $(if ($size -gt 400MB) { 'Blocker' } else { 'Warning' })
                        Reason = $(if ($size -gt 400MB) {
                            'Exceeds GEI 400 MiB import limit.'
                        } else {
                            'Within GEI import limit, but exceeds normal GitHub 100 MiB file limit.'
                        })
                    })
                }
            }
        }
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not read all reachable object sizes.'
    }
    if ($refs.Count -eq 0 -or $objectCount -eq 0) {
        throw 'No referenced history found; empty/unborn repositories cannot be assessed.'
    }

    $fileBlockers = @($largeFiles | Where-Object Severity -eq 'Blocker')
    $blocked = $totalBlobBytes -gt 40GB -or $fileBlockers.Count -gt 0 -or $longRefs.Count -gt 0
    $result = [pscustomobject]@{
        SchemaVersion = 2
        CheckedAtUtc = [DateTime]::UtcNow.ToString('o')
        RepositoryPath = $repository
        MigrationMethod = 'GitHub Enterprise Importer (ADO Cloud to GitHub Enterprise Cloud)'
        Status = $(if ($blocked) { 'Blocked' } elseif ($incomplete) { 'Incomplete' } elseif ($largeFiles.Count) { 'Warning' } else { 'MeasuredChecksPassed' })
        ChecksComplete = -not $incomplete
        CheckMode = $(if ($SizeOnly) { 'SizeOnly (health checks explicitly skipped)' } else { 'RepositoryPreflight' })
        AssessmentScope = 'These checks are a minimal technical preflight, not a comprehensive set of migration requirements. Passing them is not migration approval.'
        ChecksIncluded = @(
            'Historical Git file sizes'
            'Total unique reachable blob size'
            'Git reference-name UTF-8 byte lengths'
            'Branch, tag, remote-tracking ref and reachable commit counts'
            if (-not $SizeOnly) {
                'Git integrity (git fsck --full)'
                'Repository health (git-sizer --verbose)'
                'Git object storage (git count-objects -vH)'
                'Historical LFS usage inventory'
            }
        )
        HealthChecks = $health
        LfsSummary = $lfsSummary
        Tools = $tools
        SnapshotCreatedByThisRun = [bool]$CloneFrom
        FullMigrationReadiness = 'Not assessed'
        Limits = @{
            GeiFileBytes = 400MB
            NormalGitHubFileBytes = 100MB
            RepositoryBlobBytes = 40GB
            RepositoryLimitStatus = 'Public preview; confirm availability for your migration.'
            RefNameUtf8Bytes = 255
        }
        Measurements = @{
            RefCount = $refs.Count
            BranchCount = $branchCount
            TagCount = $tagCount
            RemoteTrackingRefCount = $remoteTrackingCount
            CommitCount = $commitCount
            ReachableObjectCount = $objectCount
            UniqueBlobCount = $blobCount
            TotalUniqueBlobBytes = $totalBlobBytes
            TotalUniqueBlobGiB = [Math]::Round($totalBlobBytes / 1GB, 6)
            RepositorySizeExceeded = $totalBlobBytes -gt 40GB
            LargestBlobBytes = $largestBlobBytes
        }
        LargeFiles = @($largeFiles.ToArray())
        OversizedRefs = $longRefs
        RequiredFollowUp = @(
            'Confirm this snapshot includes every source branch and tag; prefer a fresh full mirror.'
            'Validate the 40 GiB public-preview limit with GitHub for your destination.'
            'Check authentication, destination rulesets, permissions, metadata, integrations, and cutover readiness separately.'
        )
        Scope = 'Unique blobs reachable from all local refs, including remote-tracking refs. Excludes unreachable objects, reflogs, working-tree changes and external LFS content. A representative path is not a complete list of names for an object.'
        DocumentationCheckedOn = '2026-12-15'
        Source = 'https://docs.github.com/en/migrations/using-github-enterprise-importer/ado/understand-migrations-from-azure-devops-to-github'
    }
    $json = $result | ConvertTo-Json -Depth 8
    if ($ReportPath) {
        # CreateNew prevents accidental overwriting, including a concurrent writer.
        $reportFile = [IO.File]::Open(
            $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath),
            [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None
        )
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $reportFile.Write($bytes, 0, $bytes.Length)
        }
        finally {
            $reportFile.Dispose()
        }
    }
    Write-Output $json
    if ($incomplete) { exit 2 }
    if ($blocked) { exit 1 }
    exit 0
}
catch {
    Write-Error -Message "GEI size scan failed: $($_.Exception.Message)" -ErrorAction Continue
    exit 2
}
finally {
    if ($objectListPath) {
        Remove-Item -LiteralPath $objectListPath -ErrorAction Stop
    }
}
