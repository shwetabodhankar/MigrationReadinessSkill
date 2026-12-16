---
name: repo-migration-readiness
description: "Assess Azure DevOps repository technical migration readiness for GitHub Enterprise Importer: optional mirror clone and tool installation, Git integrity, git-sizer health, object storage, LFS inventory, branch/tag/commit counts, and historical size limits."
---

# Repository migration readiness

## Scope and safeguards

Use this technical skill for GitHub Enterprise Importer (GEI), not a standard
Git push. It complements, but does not replace, operational migration readiness.
Requires PowerShell 7+, Git, git-sizer, and Git LFS for a full preflight.
The bundled script reads existing repositories without modifying them. An explicit
`-CloneFrom` creates a new mirror at a previously nonexistent destination.
It never fetches into existing repositories, migrates, or rewrites history.

Ask for a local full mirror or complete clone. Do not scan unrelated repositories.
Explain that checking large histories can take time and use temporary disk space
for an object listing. Never request tokens in chat or embed credentials in URLs.
Obtain approval separately before any network clone or history rewriting.
Never install missing dependencies without approval. Use `-InstallMissingTools`
only when the user has authorized downloads; otherwise report missing tools as
incomplete. Git and PowerShell must already be installed.

## Procedure

1. Confirm GEI is the selected migration method and the source is ADO Cloud.
2. Confirm which local repository snapshot to inspect. Prefer a fresh full mirror
   containing all source branches and tags. A normal clone may be stale or omit
   refs, even if it is not shallow. The script cannot prove remote completeness.
3. Check current GitHub documentation before relying on thresholds:
   <https://docs.github.com/en/migrations/using-github-enterprise-importer/ado/understand-migrations-from-azure-devops-to-github>.
   The bundled defaults were verified on 2026-12-15:
   - Files greater than 400 MiB: GEI blocker.
   - Files greater than 100 MiB through 400 MiB: post-import maintenance warning,
     not a GEI file-size blocker.
   - Sum of unique reachable blob bytes greater than 40 GiB: blocker against the
     documented public-preview threshold. Confirm preview applicability.
   - Full ref names greater than 255 UTF-8 bytes: blocker.
   Do not silently use these defaults if the published limits have changed.
4. Run the bundled script as a child PowerShell process, not by dot-sourcing.
   By default it runs:
   - `git fsck --full` for repository integrity.
   - `git-sizer --verbose` for health analysis; preserve its warnings for review.
   - `git count-objects -vH` for loose/packed object storage.
   - `git lfs ls-files --all` for historical LFS usage, not content validation.
   - Separate branch, tag, remote-tracking ref and reachable commit counts.
   - The existing historical blob size, total unique blob and ref-name checks.
   Each external check has status, exit code and captured output in JSON.

   ```powershell
   pwsh -NoProfile -File "$HOME\.copilot\skills\repo-migration-readiness\scripts\Get-RepoMigrationReadiness.ps1" `
     -RepositoryPath "C:\Migration\ContosoProject.git" `
     -ReportPath "C:\Migration\contoso-gei-size.json"
   $scanExitCode = $LASTEXITCODE
   ```

   After authorization, add `-InstallMissingTools` to install missing git-sizer
   and Git LFS. This Windows-only option:
   - Reuses existing executables first, then the skill's portable cache.
   - Downloads pinned official release ZIPs from github/github/git-sizer and
     git-lfs/git-lfs, verifying hard-coded SHA-256 checksums before extraction.
   - Uses `%LOCALAPPDATA%\Copilot\repo-migration-readiness\tools`, without admin
     rights, permanent PATH changes, or package managers.
   - Executes tools by their full paths and verifies version responses.
   - Does not run `git lfs install`, bundled setup scripts, or change Git hooks.
   - Fails explicitly on download, checksum, extraction or execution errors.
   - Supports Windows x64, x86 and ARM64. git-sizer uses its x64 release on ARM64,
     requiring Windows x64 emulation; Git LFS uses its native ARM64 release.
   - Is incompatible with `-SizeOnly`, which needs neither tool.

   The ZIPs (including licenses) are retained with the installed executables.
   Tools are pinned to git-sizer 1.6.0 and Git LFS 3.8.1. Updating a pin requires
   verifying the corresponding official release's SHA-256 checksum.
   Cached tools can be reused on later runs without the installation switch.
   This installs binaries only; it does not fetch LFS payloads.

   To create a fresh mirror, only after approval:

   ```powershell
   pwsh -NoProfile -File "$HOME\.copilot\skills\repo-migration-readiness\scripts\Get-RepoMigrationReadiness.ps1" `
     -CloneFrom "https://dev.azure.com/ORG/PROJECT/_git/REPO" `
     -RepositoryPath "C:\Migration\REPO.git"
   ```

   Existing destinations are refused. HTTPS URLs must not contain credentials,
   query strings or fragments; use Git's credential manager. Local source paths
   are also supported. Failed clone destinations are retained for inspection.
   Cloning does not fetch LFS payloads.

   Adjust the script path relative to the installed skill location. ReportPath is
   optional and must not already exist. Read JSON output or the saved JSON report.
   `-SizeOnly` explicitly skips external health/LFS checks; counts still run.
   This is a reduced assessment, not an equivalent substitute for full preflight.
5. Interpret exit codes: 0 = selected checks passed (possibly with warnings);
   1 = measured size/ref blocker; 2 = scan failed or incomplete, including any
   missing tool or failed external check. If a blocker and incomplete checks
   coexist, JSON retains Blocked status but exit code is 2. Never translate
   exit 0 into approval to migrate. Surface errors; do not report an errored scan
   as clean. An existing report is not evidence that the latest invocation passed.
6. Summarize measured totals, large-file object IDs and representative paths,
   long refs, counts, integrity results, storage, git-sizer output and LFS usage.
   Introduce the report with `ChecksIncluded` and `AssessmentScope`: these are a
   minimal technical preflight, not a comprehensive set of migration requirements.
   Do not include routine single-commit/single-push size disclaimers, an exhaustive
   "not covered" list, or imply that passing checks proves full migration readiness.
   If directly asked about a capability outside this scope, explain it accurately.
   Surface warnings even when tools exit zero, and distinguish unreferenced
   dangling objects from corruption. State snapshot limitations and follow-ups.
   Always include the report's `LfsSummary.Message`:
   - `NoneFound`: "No LFS-managed files found in scanned history."
   - `Detected`: report the inventory entry count and listed files. Entries may
     include historical versions; do not describe the count as unique filenames.
   - `Unknown`: inventory failed or a tool is missing; never say no LFS files.
   - `NotChecked`: inventory explicitly skipped in SizeOnly mode.
   LFS reporting is usage-only. Do not assess LFS content migration readiness or
   add boilerplate asking for content validation, availability, or transfer checks.

## Interpretation and safeguards

- The size metric is unique reachable blob bytes, consistent with the GitHub
  guidance to review total blob size with git-sizer. It is not working-folder
  size, compressed pack size, or pull-request metadata archive size.
- Secrets, permissions, destination rules, active PRs/pipelines, and migration
  metadata are outside this check. Integrity is checked with `git fsck --full`
  in full mode, not in SizeOnly mode.
- Never automatically remove large files or rewrite history. Such changes need
  an agreed remediation plan, backups, and coordination with repository users.

Example: a 150 MiB historical file is a warning, not a GEI import blocker.
A deleted 401 MiB historical file is still a blocker if reachable from a ref.

## Tests

Run integration tests from this skill directory (requires Git LFS; missing
git-sizer is tested as an explicit incomplete assessment):

```powershell
pwsh -NoProfile -File ".\tests\Test-GeiRepositorySize.Tests.ps1"
pwsh -NoProfile -File ".\tests\PortableTools.Tests.ps1"
```

Tests create an isolated temporary Git repository and zero-filled files.
Allow about 1 GiB of logical fixture data and time for Git hashing/compression.
Only that uniquely named temporary fixture directory is removed afterward.
