Prompt Saver's security gate blocks this build because it ships components with High or Critical vulnerabilities, and the available updates did not clear them:

{{findings}}

Change the application so the shipped payload no longer contains the vulnerable component versions. In order of preference:

1. Move to a version outside the affected range, including an older clean one.
2. Remove the component, or use one that Windows supplies and services.
3. Replace the component with a maintained alternative.

Rules:

- Read README.md, .github/repo-index.md and docs/release-security.md first.
- Keep every user-visible feature, the database format, and existing prompts, settings and backups working. Never delete or rewrite user data.
- Change only files under src, tests and packaging, plus Directory.Packages.props, PromptSaver.sln, README.md and CHANGELOG.md. Changes anywhere else are rejected.
- Do not suppress, ignore, skip or weaken any check, warning, audit or test. Do not delete tests. Do not change VersionPrefix.
- Add or update tests for behavior you change. If packages change, regenerate the packages.lock.json files with `dotnet restore PromptSaver.sln --force-evaluate`.
- Add one short line about the change under the newest heading in CHANGELOG.md. Do not claim that a vulnerability is fixed when the component is only supplied by someone else.
- Do not commit, push or contact GitHub.

Before finishing, `./scripts/Invoke-LocalCi.ps1` must pass. Then check that a published build no longer contains the listed components. If no safe change exists, leave the files unchanged and say why.