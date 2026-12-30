# Changelog

## 1.0.5 - Automatic security release

- Rebuilt with the current .NET 10 servicing runtime.
- Installs for the current user, in `%LOCALAPPDATA%\Programs\Prompt Saver`,
  without administrator approval.
- **Uninstall 1.0.4 or older first.** Those versions were installed for all users
  and cannot be upgraded in place; the installer stops and says so. Prompts and
  settings are kept.
- Adds an optional script that installs new releases automatically.

## 1.0.4 - Automatic security release

- Rebuilt with the current .NET 10 servicing runtime.
- Security updates, rebuilds, redesigns and releases are now automatic.

## 1.0.3 - SQLite from Windows

- Uses the SQLite built into Windows (`winsqlite3.dll`) instead of shipping a
  copy, so SQLite fixes arrive through Windows Update. This does not itself fix
  CVE-2026-154739 or CVE-2026-154740, which had no released SQLite fix when this
  version was prepared. Install current Windows updates.
- Requires Windows 11, or Windows 10 22H2 with current updates. If Windows has
  SQLite older than 3.37, Prompt Saver says so instead of opening the database.
- Database format, prompts and settings are unchanged.
- Releases with known high/critical vulnerabilities are now withdrawn
  automatically, even when no fix exists, with a public security notice for each.
- Removes the SQLite CLI VEX exception; the payload gate now has no exceptions.

The planned public release is explicitly **UNSIGNED**, not a verified publisher
identity. Interactive installation, repair, upgrade, uninstall,
UI/accessibility, and dedicated-hardware performance remain manual
qualification boundaries, not claimed automated coverage.

## 1.0.2 - Library double-click open

- Double-clicking a prompt row in the Prompt Library opens that prompt in the
  detail view while ignoring double-clicks on row action buttons, column
  headers, empty grid space, and non-left mouse buttons.
- Retains the 1.0.1 security-serviced runtime packs (`10.0.16`), native SQLite
  (`3.54.0` via `SQLitePCLRaw 2.1.14`), component SBOMs, payload/advisory gates,
  and scoped SQLite CLI VEX evidence without changing data formats or storage
  integration.

The planned public release is explicitly **UNSIGNED**, not a verified publisher
identity. Checksums and provenance establish integrity/source, not trust in an
Authenticode publisher. Follow organizational installation policy.

Native x64/ARM64 candidates run fast tests, strict MSI/PE/ReadyToRun contracts,
administrative extraction with exact payload comparison, component scans, and
the critical-advisory negative control. The protected release repeats the final
payload gates. Interactive installation, repair, upgrade, uninstall,
UI/accessibility, and dedicated-hardware performance remain manual
qualification boundaries, not claimed automated coverage.

## 1.0.1 - Security servicing

Replacement for the vulnerable bundled components in 1.0.0. Publication must
complete the protected release workflow; use only the completed
[latest release](https://github.com/hoopdad/prompt-saver/releases/latest).

- Updates Microsoft libraries and both bundled .NET runtime packs from
  10.0.12 to 10.0.16, and native SQLite from 3.53.3 to 3.54.0 through
  SQLitePCLRaw 2.1.14. No application behavior or data format changes.
- Adds component SBOMs, native payload/advisory monitoring, checksums and
  final-byte provenance. Applicable high/critical advisories block publication.
- Preserves the raw SQLite CLI advisory CVE-2026-119586 with a narrowly scoped,
  evidence-backed not-affected VEX determination: the reviewed engine library
  ships without the vulnerable CLI. This is not a general SQLite exception;
  see [the applicability evidence](docs/release-security.md#cve-2026-119586-applicability).
- Corrects MSI authoring for enabled ICE validation, preserving per-machine
  installation, architecture separation and user data.

The planned public release is explicitly **UNSIGNED**, not a verified publisher
identity. Checksums and provenance establish integrity/source, not trust in an
Authenticode publisher. Follow organizational installation policy.

Native x64/ARM64 candidates run fast tests, strict MSI/PE/ReadyToRun contracts,
administrative extraction with exact payload comparison, component scans and
a real critical-advisory negative control. The protected release repeats the
final payload gates. Interactive installation, repair, upgrade, uninstall,
UI/accessibility and dedicated-hardware performance remain manual qualification
boundaries, not claimed automated coverage.

## 1.0.0 - 2026-10-10

First public release of Prompt Saver, a local-first Windows prompt library.

### Included

- Capture, draft recovery, save/copy shortcuts, and editable prompt metadata.
- SQLite persistence and full-text search, a sortable paginated library,
  prompt duplication/deletion, and intent review/reclassification/merge.
- Optional Ollama and OpenAI-compatible metadata enrichment, strict response
  validation, connection diagnostics, and Windows Credential Manager keys.
- Light/dark themes, backup/restore, and separate self-contained Windows x64
  and ARM64 MSI installers. No separate .NET runtime installation is needed.
- Installation and upgrade documentation, SHA-256 checksums, and
  per-architecture SPDX file manifests.

### Installation

Download `PromptSaver-1.0.0-win-x64.msi` for Intel/AMD Windows or
`PromptSaver-1.0.0-win-arm64.msi` for ARM64 Windows from
[the release](https://github.com/hoopdad/prompt-saver/releases/tag/v1.0.0).
Close the app before installing. Installation requires Windows 10 or later
and administrator approval. Launch Prompt Saver from the Start menu.

**These installers are unsigned.** No code-signing certificate is configured.
Windows may show unknown-publisher or SmartScreen warnings; follow your
organization's security policy. Compare the downloaded MSI's SHA-256 hash
with `SHA256SUMS.txt`. Checksums verify download integrity, not publisher
identity.

Same-architecture upgrades preserve data. Uninstall the existing package
before switching architecture. Uninstalling retains
`%LOCALAPPDATA%\PromptSaver` and provider credentials; remove saved keys from
the application's Settings before uninstalling if desired.

### Verification and limitations

- Locked restore, formatting verification, and the warnings-as-errors Release
  solution build passed with zero build warnings or errors.
- All 134 executed tests passed: 39 Domain, 20 Application, 33 Infrastructure,
  31 Desktop, and 11 package tests.
- Both publishes passed native executable/SQLite architecture and ReadyToRun
  checks. MSI version, bundled runtime, upgrade/architecture rules, shortcuts,
  data/PATH isolation, and administrative extraction were checked.
- The configured NuGet feed's dependency advisory check reported no vulnerable
  direct or transitive packages.
- WiX emitted WIX1105 because machine policy prevented ICE validation; MSI
  linking and the repository's metadata/extraction tests passed.
- UI automation and dedicated-hardware performance suites each contain one
  skipped placeholder. Interactive install/repair/upgrade/uninstall,
  accessibility, startup timing, and native x64 execution were not qualified
  in this release preparation. Automated tests ran on Windows ARM64.
