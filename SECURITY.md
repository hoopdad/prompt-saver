# Security policy

The latest non-prerelease GitHub release is supported for security fixes, for
Windows x64 and ARM64. Older releases are unsupported. Bundled .NET is
self-contained: updating the machine-wide runtime does not update Prompt Saver.

Report vulnerabilities privately through this repository's **Security >
Report a vulnerability** page. Do not include prompts, provider keys, local
databases, or exploit details in public issues.

Daily maintenance checks source dependencies and the actual latest published
MSIs, including direct/transitive NuGet packages, WiX's physical tool
dependencies, and bundled .NET servicing/support. Feed failures
and high/critical known advisories fail the checks; lower-severity findings
remain in retained reports for triage. No advisory scanner proves absence of
vulnerabilities.

From 1.0.3, SQLite is the `winsqlite3.dll` component of Windows, not part of
Prompt Saver, so Windows Update services it and these checks do not cover it.
Moving to it does not by itself fix a SQLite vulnerability: a fix applies once
Microsoft releases it and the PC installs it.

Any published release with a known high/critical vulnerability, including the
latest, is withdrawn automatically by the next daily check. This applies even when
no fix exists, so there may be no download until a clean version is released.
Automatic maintenance then rebuilds, updates or redesigns the application and
publishes a new version once every check passes. That can include AI-written changes
that no person reviewed. A
public "Security notice" issue names the affected version, advisories and any
replacement. Watch this repository's **Issues** and **Releases** to be notified.
There is no in-app update check.

Version 1.0.0 was published unsigned. Checksums are integrity evidence, not
publisher authentication. Public releases may be explicitly
unsigned (the manual default) or timestamped Authenticode-signed. Build/CVE
gates, final-byte provenance and repository-enforced immutable releases apply
to both. Requested signing fails closed and never downgrades automatically.
Candidate workflows need no certificate and do not publish installers.
See [the maintenance runbook](docs/release-security.md).
