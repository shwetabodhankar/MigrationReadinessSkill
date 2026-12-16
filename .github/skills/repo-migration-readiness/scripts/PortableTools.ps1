#requires -Version 7.0

function Get-PortableToolSpec {
    param(
        [ValidateSet('git-sizer', 'git-lfs')]
        [string]$Name,
        [string]$Architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    )
    if (-not $IsWindows -or $Architecture -notin @('X64', 'Arm64', 'X86')) {
        throw 'Portable installation supports Windows x64, ARM64, and x86 only. Install the tools manually on other platforms.'
    }
    $assetArchitecture = switch ($Architecture) {
        'X86' { '386' }
        'X64' { 'amd64' }
        'Arm64' { if ($Name -eq 'git-sizer') { 'amd64' } else { 'arm64' } }
    }
    if ($Name -eq 'git-sizer') {
        $version = '1.6.0'
        $asset = "git-sizer-$version-windows-$assetArchitecture.zip"
        $project = 'github/git-sizer'
        $hashes = @{
            '386' = 'b6f487496e2a955c24f3798f60fdc2fee9c1f3c60e50df1328b1769c5be3c023'
            amd64 = 'f730701270ef9a16cc9f3bd27074f80e517d10e88f50493f643abad8415352c0'
        }
    }
    else {
        $version = '3.8.1'
        $asset = "git-lfs-windows-$assetArchitecture-v$version.zip"
        $project = 'git-lfs/git-lfs'
        $hashes = @{
            '386' = 'd036588bd9027b7bf2a57e9fcb476ab95880f078d9b0a622869f397fb9030088'
            amd64 = '5bb771c12b3dacc535e912d0270a010c209d4da2e63819c5918e3547c2defed9'
            arm64 = '7e70990e339efab3e793affb919355b548c9a41c5b6bb52d90267bcb84ba4784'
        }
    }
    [pscustomobject]@{
        Name = $Name
        Version = $version
        Architecture = $assetArchitecture
        Url = "https://github.com/$project/releases/download/v$version/$asset"
        Sha256 = $hashes[$assetArchitecture]
    }
}

function Install-PortableTool {
    param(
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)][string]$ToolsRoot
    )
    $destination = Join-Path $ToolsRoot "$($Spec.Name)-$($Spec.Version)-$($Spec.Architecture)"
    $executable = Join-Path $destination "$($Spec.Name).exe"
    if (Test-Path -LiteralPath $destination) {
        if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
            throw "Incomplete portable installation at $destination. Inspect it before retrying."
        }
        return $executable
    }
    $null = New-Item -ItemType Directory -Path $ToolsRoot -Force
    $staging = Join-Path $ToolsRoot "download-$([Guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $staging
    try {
        [Console]::Error.WriteLine("Installing portable $($Spec.Name) $($Spec.Version) ($($Spec.Architecture)) into $destination")
        $archive = Join-Path $staging 'release.zip'
        Invoke-WebRequest -Uri $Spec.Url -OutFile $archive -TimeoutSec 180 -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $Spec.Sha256) {
            throw "SHA-256 verification failed for $($Spec.Name). Nothing was installed or executed."
        }
        # Extract only the expected executable; retain the verified distribution ZIP,
        # including its license, rather than executing any bundled setup scripts.
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            $entries = @($zip.Entries | Where-Object Name -eq "$($Spec.Name).exe")
            if ($entries.Count -ne 1) {
                throw "Expected one $($Spec.Name).exe in the verified release archive."
            }
            [IO.Compression.ZipFileExtensions]::ExtractToFile(
                $entries[0], (Join-Path $staging "$($Spec.Name).exe")
            )
        }
        finally {
            $zip.Dispose()
        }
        # Directory.Move refuses to overwrite a concurrently created installation.
        [IO.Directory]::Move($staging, $destination)
        return $executable
    }
    finally {
        if (Test-Path -LiteralPath $staging) {
            Remove-Item -LiteralPath $staging -Recurse -Force
        }
    }
}

function Resolve-PreflightTool {
    param(
        [ValidateSet('git-sizer', 'git-lfs')]
        [string]$Name,
        [switch]$InstallMissingTools,
        [string]$ToolsRoot = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Copilot\repo-migration-readiness\tools')
    )
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $toolPath = $command.Source
    $origin = 'Existing'
    if (-not $toolPath -and $IsWindows) {
        $spec = Get-PortableToolSpec $Name
        $cached = Join-Path $ToolsRoot "$($spec.Name)-$($spec.Version)-$($spec.Architecture)\$Name.exe"
        if (Test-Path -LiteralPath $cached -PathType Leaf) {
            $toolPath = $cached
            $origin = 'PortableCache'
        }
        elseif ($InstallMissingTools) {
            $toolPath = Install-PortableTool -Spec $spec -ToolsRoot $ToolsRoot
            $origin = 'Installed'
        }
    }
    if (-not $toolPath) {
        return [pscustomobject]@{
            Name = $Name; Status = 'Incomplete'; Path = $null; Origin = 'Missing'
            Version = $null
            Message = "Required tool not found: $Name. On Windows, rerun with -InstallMissingTools to authorize user-local downloads."
        }
    }
    $version = @(& $toolPath '--version' 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) {
        throw "$Name failed its version check at $toolPath`: $($version -join ' ')"
    }
    if (($version -join ' ') -notmatch [regex]::Escape($Name)) {
        throw "Unexpected version response for $Name at $toolPath."
    }
    [pscustomobject]@{
        Name = $Name; Status = 'Passed'; Path = $toolPath; Origin = $origin
        Version = $version -join ' '; Message = $null
    }
}
