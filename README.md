# Repository Migration Readiness Skill

A Copilot skill and PowerShell checker for a minimal Azure DevOps Cloud to
GitHub Enterprise Importer (GEI) technical preflight.

## Checks

- Git integrity (`git fsck --full`).
- Repository health (`git-sizer --verbose`).
- Git object storage (`git count-objects -vH`).
- Historical LFS usage, explicitly reporting when no LFS-managed files are found.
- Branch, tag, remote-tracking ref, and reachable commit counts.
- Historical file sizes: warnings over 100 MiB and GEI blockers over 400 MiB.
- Total unique reachable blob size against the documented 40 GiB public-preview
  threshold, and reference names against the 255 UTF-8 byte limit.

These are a minimal technical preflight, not a comprehensive set of migration
requirements. Passing checks is not migration approval. Thresholds were verified
on 2026-12-15; confirm current [GitHub documentation](https://docs.github.com/en/migrations/using-github-enterprise-importer/ado/understand-migrations-from-azure-devops-to-github)
and public-preview applicability before relying on them.

## Requirements

- PowerShell 7+ and Git.
- git-sizer and Git LFS for full checks.
- A complete local clone/mirror, or repository read access to create a mirror.
- A Copilot client supporting skills for conversational use. The script can also
  run independently.

## Install for your user

Clone this repository, then run from its root:

```powershell
$source = Join-Path (Get-Location) '.github\skills\repo-migration-readiness'
$skillsRoot = Join-Path $HOME '.copilot\skills'
$target = Join-Path $skillsRoot 'repo-migration-readiness'
if (Test-Path -LiteralPath $target) {
    throw "Skill already exists at $target. Review it before replacing."
}
New-Item -ItemType Directory -Path $skillsRoot -Force | Out-Null
Copy-Item -LiteralPath $source -Destination $target -Recurse -ErrorAction Stop
```

Start a new chat to discover the installed skill. The repository also contains
the skill in the project-level `.github\skills` location for supported clients.

## Sample prompt

> Use the repo-migration-readiness skill to assess
> https://dev.azure.com/ORG/PROJECT/_git/REPO for GitHub Enterprise Importer
> migration. You may create a fresh mirror in C:\Migration\REPO.git and use
> -InstallMissingTools to install missing dependencies. Run the full preflight,
> list the checks performed, and summarize measurements, blockers, warnings, and
> incomplete checks. Explicitly report whether LFS-managed files were found.
> Do not push or modify the source repository.

Replace the example URL and destination. The mirror destination must not exist.
Use Git's configured authentication, not credentials embedded in URLs.

## Run without Copilot

From this repository root:

```powershell
pwsh -NoProfile -File ".github\skills\repo-migration-readiness\scripts\Get-RepoMigrationReadiness.ps1" `
  -RepositoryPath "C:\Repos\MyRepository" `
  -ReportPath "C:\Migration\readiness.json"
```

To create a new mirror and authorize missing tool installation:

```powershell
pwsh -NoProfile -File ".github\skills\repo-migration-readiness\scripts\Get-RepoMigrationReadiness.ps1" `
  -CloneFrom "https://dev.azure.com/ORG/PROJECT/_git/REPO" `
  -RepositoryPath "C:\Migration\REPO.git" `
  -InstallMissingTools
```

`-InstallMissingTools` supports Windows only. It downloads pinned official
git-sizer and Git LFS release ZIPs, verifies SHA-256 checksums, and installs into
`%LOCALAPPDATA%\Copilot\repo-migration-readiness\tools`. Existing tools are reused.
It requires no administrator rights, permanent PATH changes, or LFS hook setup.
It does not download LFS payloads. Normal scans do not modify the repository.

JSON is written to stdout; optional reports must not already exist. Review output
before sharing: reports can contain local paths, file names, and object IDs.

Exit codes:

- `0`: selected checks passed, possibly with warnings.
- `1`: measured size or reference-name blocker.
- `2`: error or incomplete checks, including missing tools. This takes precedence
  when blockers and incomplete checks coexist; JSON retains the blocker status.

`-SizeOnly` selects a reduced scan without integrity, git-sizer, storage, or LFS
inventory checks. It cannot be combined with `-InstallMissingTools`.

## Test

```powershell
pwsh -NoProfile -File ".github\skills\repo-migration-readiness\tests\PortableTools.Tests.ps1"
pwsh -NoProfile -File ".github\skills\repo-migration-readiness\tests\Test-GeiRepositorySize.Tests.ps1"
```

Integration tests require Git LFS, create temporary repositories with about
1 GiB of logical fixture data, and remove their fixtures afterward. Installer
tests substitute transport and never execute their generated fixture binaries.

See the [skill instructions](.github/skills/repo-migration-readiness/SKILL.md)
for details.
