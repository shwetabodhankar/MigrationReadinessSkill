#requires -Version 7.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\PortableTools.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) "portable-tool-tests-$([Guid]::NewGuid().ToString('N'))"

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

try {
    $null = New-Item -ItemType Directory -Path $fixture
    $payload = Join-Path $fixture 'git-sizer.exe'
    Set-Content -LiteralPath $payload -Value 'test bytes, never executed'
    $zipPath = Join-Path $fixture 'fixture.zip'
    Compress-Archive -LiteralPath $payload -DestinationPath $zipPath
    $script:downloadCount = 0
    # Substitute only transport: checksum and ZIP extraction run unmodified.
    function Invoke-WebRequest {
        param($Uri, $OutFile, $TimeoutSec, $ErrorAction)
        $script:downloadCount++
        Copy-Item -LiteralPath $zipPath -Destination $OutFile
    }
    $spec = [pscustomobject]@{
        Name = 'git-sizer'; Version = 'fixture'; Architecture = 'amd64'
        Url = 'https://example.invalid/fixture.zip'
        Sha256 = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    }
    $installed = Install-PortableTool $spec (Join-Path $fixture 'valid')
    Assert-True ((Get-FileHash -LiteralPath $installed).Hash -eq (Get-FileHash -LiteralPath $payload).Hash) 'Verified archive executable extracted correctly.'
    $cached = Install-PortableTool $spec (Join-Path $fixture 'valid')
    Assert-True ($cached -eq $installed -and $script:downloadCount -eq 1) 'Existing installation is reused without downloading.'

    $spec.Sha256 = '0' * 64
    $rejected = $false
    try { $null = Install-PortableTool $spec (Join-Path $fixture 'invalid') }
    catch {
        $rejected = $_.Exception.Message -match 'SHA-256 verification failed'
    }
    Assert-True $rejected 'Checksum mismatch fails explicitly.'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $fixture 'invalid') -Force).Count -eq 0) 'Checksum failures leave no installed or temporary executable.'

    & {
        function Get-Command { param($Name, $CommandType, $ErrorAction) return $null }
        function Install-PortableTool { param($Spec, $ToolsRoot) throw 'authorized-install-requested' }
        $missing = Resolve-PreflightTool -Name git-sizer -ToolsRoot (Join-Path $fixture 'absent')
        Assert-True ($missing.Status -eq 'Incomplete') 'Missing tools are not downloaded without opt-in.'
        $requested = $false
        try {
            $null = Resolve-PreflightTool -Name git-sizer -ToolsRoot (Join-Path $fixture 'absent') -InstallMissingTools
        }
        catch { $requested = $_.Exception.Message -eq 'authorized-install-requested' }
        Assert-True $requested 'Opt-in authorizes installation of a missing tool.'
    }
    Write-Host 'PASS: checksum verification, safe extraction, cache reuse, checksum failure cleanup, and explicit installation opt-in.'
}
finally {
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
