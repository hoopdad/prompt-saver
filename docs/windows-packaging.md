# Windows packaging

Prompt Saver ships separate per-user MSI packages for Windows x64 and
ARM64:

```text
PromptSaver-<version>-win-x64.msi
PromptSaver-<version>-win-arm64.msi
```

Both contain self-contained, multi-file, ReadyToRun .NET publishes. The
installer never adds Prompt Saver to `PATH`, never creates a start-at-login
entry, and never owns or removes `%LOCALAPPDATA%\PromptSaver`. Upgrade, repair,
and uninstall therefore retain prompts, drafts, configuration, backups, and
logs. The MSI owns only its binaries in
`%LOCALAPPDATA%\Programs\Prompt Saver`, installer registration, and
shortcuts.

## Build unsigned local packages

From a Windows x64 or ARM64 development machine with the pinned .NET SDK:

```powershell
.\scripts\Build-WindowsPackages.ps1 -RuntimeIdentifier all -Version 1.0.0
```

Outputs:

```text
artifacts\publish\win-x64\
artifacts\publish\win-arm64\
artifacts\installers\win-x64\PromptSaver-1.0.0-win-x64.msi
artifacts\installers\win-arm64\PromptSaver-1.0.0-win-arm64.msi
artifacts\manifests\SHA256SUMS.txt
artifacts\manifests\PromptSaver-1.0.0-win-x64.spdx.json
artifacts\manifests\PromptSaver-1.0.0-win-arm64.spdx.json
```

Without `-Version`, the package script uses the desktop project's
`VersionPrefix`. An explicit version must fit Windows Installer's
three-part version limits (255.255.65535).

If a developer is running Prompt Saver directly from a publish directory, the
script does not stop that process or overwrite its loaded files. It writes the
new publish to a version-suffixed sibling and uses that clean directory for the
MSI and tests.

The build verifies the `PromptSaver.Desktop.exe` PE machine header before
linking. Package tests check that no native SQLite is shipped, then inspect MSI properties, summary
architecture, upgrade and launch-condition tables, shortcuts, absence of
`Environment`/data files, and perform an administrative extraction with
`msiexec /a`. Administrative extraction does not register or install the
product.

## Install behavior

Download the matching MSI from the
[1.0.0 release](https://github.com/hoopdad/prompt-saver/releases/tag/v1.0.0).
The 1.0.0 assets are unsigned; verify the release's `SHA256SUMS.txt` and follow
your organization's policy for unknown publishers. See the README for
interactive installation and architecture selection.

For an unattended installation, from a normal PowerShell session as the user:

```powershell
msiexec.exe /i .\PromptSaver-1.0.0-win-arm64.msi /qn /norestart /L*v .\PromptSaver-install.log
```

Use the x64 filename on Intel/AMD Windows. Windows Installer exit code `0`
means success; `3010` means success with a restart required. This command
actually installs, unlike the administrative extraction tests.

- The packages install for the current user and never require elevation.
- Versions up to 1.0.4 were per-machine. Windows Installer cannot upgrade them to a
  per-user package, so the installer detects them and stops until they are
  uninstalled, which does require elevation.
- Same-architecture major upgrades are automatic.
- Downgrades are blocked with an explicit newer-version message.
- x64 and ARM64 use separate ProductCode and UpgradeCode families.
- Each package detects the other architecture's UpgradeCode and directs the
  user to uninstall it first. Uninstalling does not remove local user data.
- A Start menu shortcut is installed by default.
- The desktop shortcut is an optional MSI feature at level 2. Install it with
  `ADDLOCAL=MainFeature,DesktopShortcutFeature`.
- Repair restores MSI-owned binaries, registration, and selected shortcuts.
- `LICENSE.txt` is included with the installed binaries.

`PROMPTSAVER_FAMILY_ID=C97D46A3-944B-4BD9-A88E-2C49ECA831F7` is embedded in
both packages as the shared release-family identifier. Separate architecture
UpgradeCodes are necessary so Windows Installer can upgrade one architecture
while treating the other as a blocking related product.

Each candidate run on a hosted x64 and ARM64 runner installs, upgrades and
uninstalls the package for real. Repair, x64-on-native-ARM64 transitions and removal
of a per-machine version remain release qualification because running them locally
would modify machine state. The release checklist must verify that
`%LOCALAPPDATA%\PromptSaver` has the same identity and contents before and
after each operation.

## Automatic installation

`scripts/Update-PromptSaver.ps1` keeps one computer on the latest published release.
Set it up once from a normal PowerShell session, using reviewed source on main:

```powershell
.\scripts\Update-PromptSaver.ps1 -Register
```

This copies the script to `%LOCALAPPDATA%\Programs\Prompt Saver Updater` and adds a
**Prompt Saver Updater** scheduled task, which runs as you, without elevation, daily
at 09:00 or as soon as possible after a missed run. You must be signed in. It upgrades an existing per-user installation only: a newer version, the same
architecture, and an installer that matches the checksum published with the release. It waits
for the next run while Prompt Saver is open. Withdrawn releases are never installed.
Results are in `update.log` in that folder, and a failed update also shows a Windows
notification.

The installers are unsigned, so the checksum proves the download is intact, not who
built it. Anyone able to publish a release here can run code as you on a computer that
uses this task. Run `-Register` again to pick up changes to the script, or
`-Unregister` to remove it.

## WiX license/toolchain decision

The accepted design originally pinned `WixToolset.Sdk` 7.0.0. A normal build
without any acceptance property fails with:

```text
WIX7015: You must accept the Open Source Maintenance Fee (OSMF) EULA to use
WiX Toolset v7.
```

The build does not accept that agreement on the user's behalf. Packaging uses
`WixToolset.Sdk` 4.0.6 instead, which is available from the configured feed,
builds both x64 and ARM64 MSI packages, and preserves the selected MSI/data
semantics without a new EULA. Moving back to WiX 7 requires the repository
owner to review and accept the WiX OSMF terms outside this build, then
deliberately update the pinned SDK.

WiX may emit WIX1105 on a non-elevated development machine when Windows policy
prevents ICE validation. Linking and the repository's read-only MSI database
tests still run. Protected release infrastructure should run ICE validation
where policy permits.

## Signed releases

`.github/workflows/release-windows.yml` uses the protected
`release-signing` environment. Repository administrators must configure:

- `WINDOWS_SIGNING_CERTIFICATE_BASE64`
- `WINDOWS_SIGNING_CERTIFICATE_PASSWORD`

The workflow signs published PE files, rebuilds the MSIs from signed inputs,
signs and verifies each MSI, regenerates checksums/SBOMs, runs package tests,
and prepares complete draft assets before one immutable publication.
Dispatch on main only; tag pushes do not publish. Automatic maintenance also
dispatches it, unsigned.
No certificate material is written to the repository. See
[release security maintenance](release-security.md) for native candidate,
component/runtime monitoring, final-byte provenance and publication gates.

## Release qualification

Run the complete automated local gate before publishing:

```powershell
.\scripts\Invoke-LocalCi.ps1 -IncludePackages -RuntimeIdentifier all -Version 1.0.0
```

This runs locked restore, formatting verification, a warnings-as-errors
Release build, Domain/Application/Infrastructure/Desktop tests, both native
publishes, and MSI metadata/extraction tests. Package tests also check that
the application file version matches the installer and the .NET runtime is
included. SHA-256 checksums must be checked again after downloading release
assets.

The UI automation and dedicated-hardware performance projects currently
contain skipped placeholders, not completed qualification. Automated package
inspection does not prove interactive install/repair/upgrade/uninstall,
screen-reader behavior, or startup performance. Record those untested areas
in release notes rather than claiming that they passed. Do not install or
uninstall the product as part of routine local CI.
