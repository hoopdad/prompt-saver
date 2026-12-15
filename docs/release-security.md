# Release security maintenance

## Design and checks

PRs and main run `CI / build-and-test`, `Windows candidate / Native candidate
(win-x64)` and `(win-arm64)`, plus `Security maintenance / Source dependency
audit`, `CSharp CodeQL` and both `Published payload` jobs. Administrators own
required-check rules, immutable releases and the protected `release-signing`
environment; workflows do not change repository settings.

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
keypaths as ICE requires; product registration and binary installation remain
per-machine and the desktop shortcut remains optional. Cross-architecture
detection has no artificial upper version bound. The language-neutral SQLite
DLL is a companion of the application executable for MSI versioning; its
third-party resources are not modified or assigned a fabricated language.
ICE checks stay enabled.

The actual bundled NETCore and WindowsDesktop runtime pack identities come from
the payload's `.deps.json`, not the SDK version. Builds resolve .NET 10's latest
supported runtime from Microsoft's releases metadata and explicitly pass
`RuntimeFrameworkVersion`; scanning verifies both actual pack versions.
SQLite's native version is read through `sqlite3_libversion` on its matching
architecture. Syft generates a CycloneDX component SBOM, augmented with those
runtime identities and native SQLite CPE/version/hash. Grype scans that SBOM
using an explicitly updated healthy database, with its documented 120-hour
maximum built-age policy. Scanner binaries are version/SHA-256 pinned; update
discovery records current upstream scanner and WiX releases. Known high/critical
advisories block; lower severities remain visible for triage.

Legacy SPDX file inventories are preserved for integrity; they are not treated
as component vulnerability inventories. The daily scan downloads the actual
published MSI, verifies GitHub SHA-256 digest and release checksums, extracts
without installation, then inventories/scans its payload even for unsigned
1.0.0. It does not rebuild an old tag and claim that is the published artifact.

All failing jobs retain available diagnostics for 14-30 days. Scheduled checks
on main maintain one bot-authored issue by editing/reopening it, not posting
daily duplicate issues. To investigate, use Actions job logs and the
`source-security-evidence`, `released-security-evidence-*`, and
`candidate-evidence-*` artifacts. A nonzero scanner/feed exit is not a clean
result. Never add ignore lists simply to turn a failed check green.

## Public release procedure

1. Update `VersionPrefix`, package/library locks and related release notes in a
   reviewed PR. Merge through main's required checks.
2. Both release modes use the owner-approved, main-only `release-signing`
   environment. Unsigned publication is explicitly allowed and is the manual
   default; the title and notes must warn that publisher identity is unverified.
   To request signing, administrators must provision a real code-signing
   certificate/password. Missing/invalid signing material fails closed when
   requested; it never silently downgrades to unsigned.
3. Dispatch `Protected Windows Release` on current main with that exact fresh
   three-part version. No tag push publishes automatically. Existing tags or
   releases are rejected; there is no asset clobber.
4. After native candidates pass, signed mode signs/timestamps/verifies PE
   inputs, repackages, then signs/timestamps/verifies MSI bytes. Unsigned mode
   skips only those signing commands. Both modes run credential-free strict
   package tests and native final-audit scans. Final MSI and application EXE
   signature states must match the requested mode and are recorded per RID.
5. Publication whitelists exactly both MSIs, both file SPDX inventories, both
   component CycloneDX SBOMs and both payload inventories. A source/run/artifact
   release record (including actual signing states) and checksums bind the final bytes. Provenance attests final
   assets/SBOMs/checksums. All assets are uploaded into one draft, remote digests
   checked, then the draft is published once. Immutability must be confirmed.
   Uncertain mutations or incomplete drafts require inspection, never blind retry.

## Qualification boundaries

No signing certificate is fabricated and no new public release is created
during maintenance implementation. Native candidates and scanner execution must
be verified by actual hosted run results, not runner documentation.
UIAutomation/performance projects contain skipped placeholders. Administrative
MSI extraction is not interactive installation, repair, upgrade, uninstall,
accessibility or dedicated-hardware performance qualification. Record these
manual boundaries honestly in release notes.
