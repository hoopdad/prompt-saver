# Security policy

The latest non-prerelease GitHub release is supported for security fixes, for
Windows x64 and ARM64. Older releases are unsupported. Bundled .NET is
self-contained: updating the machine-wide runtime does not update Prompt Saver.

Report vulnerabilities privately through this repository's **Security >
Report a vulnerability** page. Do not include prompts, provider keys, local
databases, or exploit details in public issues.

Daily maintenance checks source dependencies and the actual latest published
MSIs, including direct/transitive NuGet packages, WiX's physical tool
dependencies, bundled .NET servicing/support, and native SQLite. Feed failures
and applicable high/critical known advisories fail the checks; lower-severity findings
remain in retained reports for triage. No advisory scanner proves absence of
vulnerabilities.

Raw scan reports are retained even when a reviewed, exact-component OpenVEX
statement establishes non-applicability. The current narrowly scoped SQLite
CLI determination and its executable/source/hash invariants are documented in
the runbook; changed components require re-evaluation.

Version 1.0.0 was published unsigned. Checksums are integrity evidence, not
publisher authentication. Owner-approved public releases may be explicitly
unsigned (the manual default) or timestamped Authenticode-signed. Build/CVE
gates, final-byte provenance and repository-enforced immutable releases apply
to both. Requested signing fails closed and never downgrades automatically.
Candidate workflows need no certificate and do not publish installers.
See [the maintenance runbook](docs/release-security.md).
