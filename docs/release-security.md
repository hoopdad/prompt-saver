# Release security maintenance

## Design and checks

PRs and main run `CI / build-and-test`, `Windows candidate / Native candidate
(win-x64)` and `(win-arm64)`, plus `Security maintenance / Source dependency
audit` and `CSharp CodeQL`. Both `Published payload` jobs run daily or on manual
security dispatch, not on every PR/main push. Administrators own
required-check rules, immutable releases and the main-only `release-signing` and
`release-maintenance` environments; workflows do not change these settings.

Candidates run on `windows-latest` x64 and `windows-11-arm` ARM64, using the
existing Microsoft Testing Platform, locked restore, format/build/tests and
strict MSI tests. Each native runner builds both RIDs to preserve cross-package
contracts, extracts its native MSI administratively, compares every payload
byte with publish output, and scans that extracted payload. These are private
Actions artifacts, not public releases. Both scheduled and manually dispatched
security maintenance also inspect the latest supported published release.

Source checks probe the effective configured NuGet service's advisory index and
all pages, requiring a nonempty complete dataset (empty delta pages are valid).
HTTP retrieval metadata is retained without inventing a freshness SLA for
unchanged advisory data. Direct and transitive NuGet vulnerability and update
reports are retained for all projects. WiX SDK is currently pinned to `4.0.6`;
the audit derives its actual project pin. Physical runtime assets in its `.deps.json` files are
audited separately from framework metadata and PackageReferences. New WiX
licensing terms must never be accepted automatically.

Hosted ICE validation exposed legacy authoring defects hidden by local
non-elevated validation. Non-advertised shortcut components now use HKCU
keypaths as ICE requires; the desktop shortcut remains optional. Product
registration and binaries are per-user from 1.0.5 and were per-machine before. Cross-architecture
detection has no artificial upper version bound. ICE checks stay enabled.

The actual bundled NETCore and WindowsDesktop runtime pack identities come from
the payload's `.deps.json`, not the SDK version. Builds resolve .NET 10's latest
supported runtime from Microsoft's releases metadata and explicitly pass
`RuntimeFrameworkVersion`; scanning verifies both actual pack versions.
From 1.0.3 no native SQLite ships; the inventory records that Windows supplies
`winsqlite3.dll`. For earlier releases the scan reads the bundled version through
`sqlite3_libversion` on its matching architecture. Syft generates a CycloneDX
component SBOM, augmented with the runtime identities and any bundled SQLite
CPE/version/hash. Grype scans that SBOM
using an explicitly updated healthy database, with its documented 120-hour
maximum built-age policy. Scanner binaries are version/SHA-256 pinned; update
discovery records current upstream scanner and WiX releases. Known high/critical
advisories block without exceptions; lower severities remain visible for triage.
Every scan also adds a synthetic vulnerable runtime and must block it.

Legacy SPDX file inventories are preserved for integrity; they are not treated
as component vulnerability inventories. The daily scan downloads the actual
published MSI, verifies GitHub SHA-256 digest and release checksums, extracts
without installation, then inventories/scans its payload even for unsigned
1.0.0. It does not rebuild an old tag and claim that is the published artifact.

All failing jobs retain available diagnostics for 14-30 days. Scheduled checks
on main maintain one bot-authored issue by editing/reopening it, not posting
daily duplicate issues. It names each high/critical advisory, component and known
fixed version. To investigate, use Actions job logs and the
`source-security-evidence`, `released-security-evidence-*`, and
`candidate-evidence-*` artifacts. A nonzero scanner/feed exit is not a clean
result. Never add ignore lists simply to turn a failed check green.

## Withdrawing vulnerable releases

After the `Published payload` jobs finish on main, whether or not they pass,
`Withdraw vulnerable releases` runs `scripts/Remove-VulnerableReleases.ps1` over
every published stable release, including the latest:

1. Download its CycloneDX SBOMs, check GitHub's SHA-256 digests, and scan them with
   the current advisory database. A release's own published VEX is honored.
2. With no high/critical match, keep the release.
3. Otherwise open one public "Security notice" issue recording the advisories,
   installer digests and any newer clean version, then return the release to draft.
   If GitHub refuses that for an immutable release, delete the release. Its Git tag
   and source stay; version numbers are never reused.

Releases are withdrawn oldest first, so GitHub never promotes an older vulnerable
release to Latest. Missing SBOMs, digest mismatches, feed errors and scanner errors
fail the job without withdrawing that release. A retry reuses an existing
bot-authored notice. `withdrawal-evidence` keeps each decision for 90 days.

### When a vulnerability has no fix

A missing fix is not an exception. The vulnerable release is withdrawn even if that
leaves nothing to download, and the candidate and release gates refuse to publish a
new build that contains the component. While nothing is published the daily run
passes, but the maintenance issue stays open, and automatic maintenance tries to
redesign around the component. In order of preference:

1. Update to a version outside the affected range, including an older clean one.
2. Remove the component, or use one that Windows supplies and services. 1.0.3 did
   this for SQLite.
3. Replace the component.
4. Wait for the fix with nothing published.

Keeping the release up with a warning, a grace period and time-limited exceptions
were rejected because each continues to distribute a known vulnerability.

GitHub notifies people who watch the repository's Issues or Releases. The
application has no update check, so it cannot reach other users.

## Automatic maintenance

The owner permanently authorized automated rebuilds, redesign around
vulnerabilities with no fix, removal of vulnerable releases and publication on
2026-12-30. No step needs a person or a particular computer. The same day, the owner
also permanently approved automatically installing the latest secure version on their
own computer; see "Automatic installation" in `docs/windows-packaging.md`.

`.github/workflows/maintenance.yml` starts after each daily security run on main:

1. If main's `VersionPrefix` has no published release, for example because the
   daily run just withdrew it, prepare the next unused version. Rebuilding also
   picks up the latest .NET 10 servicing runtime.
2. Merge open Dependabot updates that passed every required check into
   `automation/maintenance`. For a new version, updates only need
   `build-and-test`, because one update alone may not clear the payload gate.
3. Open one pull request and wait for main's required checks. They judge the
   combined result; there is no bypass.
4. If a high/critical finding still blocks a new version, Copilot CLI writes a
   redesign from `.github/prompts/redesign.md`. That job can only read the
   repository. A separate job rejects a patch that touches workflows, scripts or
   build settings, suppresses a check, or removes tests. The required checks then
   run again. Copilot tries the same findings at most three times.
5. Merge the exact checked commit, run **Protected Windows Release** unsigned,
   comment on and close notices that said no fix was available, and start a final
   security run.

Accepted risk: a redesign is merged and published after automated checks only, so
nobody reviews AI-written code first. To review them again, add a required reviewer
to the `release-signing` environment.

If a step fails, a comment on the maintenance issue mentions the owner and the next
daily run tries again. Causes that need a person include three failed redesigns,
an expired or removed deploy key, and an exhausted Copilot allowance.

The `release-maintenance` environment holds `MAINTENANCE_DEPLOY_KEY`, a write deploy
key for this repository only. It exists because GitHub holds the checks of pull
requests pushed with the workflow token. Main's rules still apply to it. To replace
it, add a new write deploy key and update that environment secret.

To publish without waiting for a finding, run **Automatic maintenance** with
`release` selected.

## Manual release procedure

Use this for feature releases and signed releases.

1. Update `VersionPrefix`, package/library locks and related release notes in a
   reviewed PR. Merge through main's required checks.
2. Both release modes use the main-only `release-signing` environment, which has
   no required reviewer. Unsigned publication is explicitly allowed and is the manual
   default; the title and notes must warn that publisher identity is unverified.
   To request signing, administrators must provision a real code-signing
   certificate/password. Missing/invalid signing material fails closed when
   requested; it never silently downgrades to unsigned.
3. Dispatch `Protected Windows Release` on current main with that exact fresh
   three-part version. No tag push publishes automatically. Existing tags or
   releases are rejected; there is no asset clobber.
4. After native candidates pass, signed mode signs/timestamps/verifies owned
   PromptSaver PE binaries only (preserving upstream third-party DLL bytes),
   inputs, repackages, then signs/timestamps/verifies MSI bytes. Unsigned mode
   skips only those signing commands. Both modes run credential-free strict
   package tests and native final-audit scans. Final MSI and application EXE
   signature states must match the requested mode and are recorded per RID.
5. Publication whitelists exactly both MSIs, both file SPDX inventories, both
   component CycloneDX SBOMs, and both payload inventories. A source/run/artifact
   release record (including actual signing states) and checksums bind the final bytes. Provenance attests final
   assets/SBOMs/checksums. All assets are uploaded into one draft, remote digests
   checked, then the draft is published once. An unpublished draft is discovered
   uniquely by exact tag and reviewed target across the paginated release
   inventory, then reread by numeric release ID; the tag REST endpoint is not
   used before publication. Immutability must be confirmed.
   Source must still equal current reviewed main and the version must be newer
   than every published stable release immediately before draft creation and
   again before finalization. Uncertain mutations or incomplete drafts require
   inspection, never blind retry.

## Qualification boundaries

No signing certificate is fabricated and no new public release is created
during maintenance implementation. Native candidates and scanner execution must
be verified by actual hosted run results, not runner documentation.
UIAutomation/performance projects contain skipped placeholders. Administrative
MSI extraction is not interactive installation, repair, upgrade, uninstall,
accessibility or dedicated-hardware performance qualification. Record these
manual boundaries honestly in release notes.

Full candidate artifacts retain their existing names and contain installers
only after all candidate gates succeed. Separate always-retained candidate
diagnostics whitelist JSON, logs, checksum/manifests and test-report extensions;
failed security gates do not distribute compiled installers or executables.

## Verified implementation evidence (2026-12-15)

- [Initial hosted security run](https://github.com/hoopdad/prompt-saver/actions/runs/49638442141)
  extracted the actual 1.0.0 MSI on native X64/X64 and Arm64/Arm64 OS/processes.
  Both payloads contained NETCore and WindowsDesktop `10.0.12`, SQLite `3.53.3`,
  and 39 distinct raw Grype advisories (28 high/critical). The healthy Grype
  database was built `2026-12-15T06:25:18Z`. This is a genuine published-runtime
  servicing failure, not a workflow execution failure.
- [Corrected source/CodeQL run](https://github.com/hoopdad/prompt-saver/actions/runs/49639760996)
  passed both jobs. NuGet's complete base contained 676 package keys; its
  incremental update was legitimately empty. Hosted NuGet, Microsoft runtime
  support metadata and Grype advisory downloads were reachable. WiX 4.0.6's
  physical tool inventory was audited separately.
- [Native package proof](https://github.com/hoopdad/prompt-saver/actions/runs/49641944843)
  built both RIDs on each native runner with ICE validation enabled and passed
  the existing metadata, PE, ReadyToRun and administrative-extraction tests.
  The remaining job failure was the payload advisory gate, not build/tests.
- [Manual feature-branch servicing candidate](https://github.com/hoopdad/prompt-saver/actions/runs/49643059156)
  requires no signing secrets and publishes no public binaries. Its
  x64 and ARM64 payloads contain both runtime packs `10.0.16` and SQLite `3.54.0` from
  SQLitePCLRaw `2.1.14`; the raw scan has one remaining high match described
  below. Both architectures built and passed package contracts; this historical
  run predates the scoped VEX gate. Local servicing validation passed 123 fast
  tests without skips.
- Native ARM64 execution against that actual MSI subsequently verified Grype's
  supported OpenVEX behavior: one unchanged raw CLI match, zero applicable
  gate matches, one explicitly retained not-affected finding. A synthetic
  vulnerable runtime negative control still failed with its critical advisory.
  [Final scoped candidate execution](https://github.com/hoopdad/prompt-saver/actions/runs/49646847727)
  and [published-release monitoring](https://github.com/hoopdad/prompt-saver/actions/runs/49646939986)
  retain the corresponding hosted evidence. Consult their actual conclusions;
  final PR verification links are recorded in the PR.

### CVE-2026-119586 applicability (1.0.1 and 1.0.2 only)

This section is historical. `New-SqliteVex.ps1` and its gate were removed in 1.0.3,
which ships no SQLite.

The [CNA record](https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/2026/119xxx/CVE-2026-119586.json)
describes the **SQLite CLI** `.recover` output being piped back into `sqlite3`,
where injected `.shell`/`.system` dot-commands are interpreted. It lists CLI
versions through 3.54.1; upgrading to 3.54.0 does **not** fix that CLI flaw.
[SQLite's documentation](https://sqlite.org/cli.html#sqlite_command_line_program_versus_the_sqlite_library)
explicitly distinguishes its CLI from the database engine library.

The verified 1.0.0 inventory contains `e_sqlite3.dll`, not the SQLite CLI.
Its only EXEs are `PromptSaver.Desktop.exe` and the .NET `createdump.exe`.
Source tag `v1.0.0` is commit `9da4f485c5e677fee65ed9fd3d93d05c11dbbb6d`;
`SqliteConnectionFactory` uses in-process `Microsoft.Data.Sqlite` commands.
The source contains no process-launch, `sqlite3` CLI or `.recover` path.
The serviced candidate has the same library-only integration.

Consequently this broad SQLite CPE match is not evidence that the CLI
vulnerable component/execution path ships in Prompt Saver. This narrow
non-applicability finding does not apply to other SQLite advisories, changed
payloads, or future CLI integration. Raw `grype.json` findings are retained
unchanged. `New-SqliteVex.ps1` issues an OpenVEX `not_affected` statement only
for this CVE and SQLite **3.54.0 / SQLitePCLRaw.lib.e_sqlite3 2.1.14**, with a
RID-specific PURL and verified native SHA-256:

| RID | Upstream native SHA-256 |
| --- | --- |
| win-x64 | `b082e8a72ad4ce908234eac970b09b7d328d16157cec34a3ebccfd9dfe2221c6` |
| win-arm64 | `e3d17b136b58e9e3f768f97ddb406cff3595632126371ad97546be368603bff6` |

These match both actual extracted hosted candidate bytes and the restored
upstream package's architecture assets. Locked NuGet content identity is
recorded alongside them. Assumptions also require exactly the two known EXEs,
the reviewed in-process integration fingerprint (line endings normalized), and
no process/CLI path in production source. Source, component or packaging
changes require applicability re-evaluation rather than carrying a wildcard
exception forward. Authenticode signing preserves third-party DLL bytes.

Native Grype consumes this OpenVEX in a separate `grype-gate.json`, retaining
the not-affected finding and rationale under `ignoredMatches`. No broad ignore
or acceptance of a vulnerable shipped component is configured. Focused fixtures
reject changed versions/hashes/packages, shipped CLI or unknown EXEs, and changed
integration paths. An actual Grype negative control adds a synthetic vulnerable
runtime and must still fail with its critical advisory; these clearly labeled
test fixtures are not part of the shipped inventory. Published 1.0.0's 3.53.3
is outside this exact VEX scope and its genuine findings remain blocking.
