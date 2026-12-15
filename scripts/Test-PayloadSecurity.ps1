[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $PublishDirectory,
    [Parameter(Mandatory)][ValidateSet('win-x64', 'win-arm64')][string] $RuntimeIdentifier,
    [Parameter(Mandatory)][string] $OutputDirectory
)
$ErrorActionPreference = 'Stop'
New-Item $OutputDirectory -ItemType Directory -Force | Out-Null
$output = [IO.Path]::GetFullPath($OutputDirectory)
$publish = [IO.Path]::GetFullPath($PublishDirectory)
& "$PSScriptRoot\Verify-PublishArchitecture.ps1" -RuntimeIdentifier $RuntimeIdentifier -PublishDirectory $publish
$expectedArchitecture = $RuntimeIdentifier.Substring(4)
if ([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString() -ine $expectedArchitecture) {
    throw "SQLite evidence requires a native $expectedArchitecture PowerShell process."
}
$tools = Join-Path $output 'tools'
New-Item $tools -ItemType Directory -Force | Out-Null
$versions = @(
    @{ name = 'syft'; version = '1.57.2'; sha256 = '0a10e03ffd124c304fd7e7491262dba2e5f68eb12378b106d7525146675b2e3a' },
    @{ name = 'grype'; version = '0.122.1'; sha256 = '24e19d6378782d2da343b80c632e342bcdd3bd1bf44e415a0ff81cf85ce1043a' }
)
foreach ($tool in $versions) {
    $archive = Join-Path $tools "$($tool.name).zip"
    Invoke-WebRequest "https://github.com/anchore/$($tool.name)/releases/download/v$($tool.version)/$($tool.name)_$($tool.version)_windows_amd64.zip" -OutFile $archive
    if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne $tool.sha256) { throw "$($tool.name) checksum mismatch." }
    Expand-Archive $archive (Join-Path $tools $tool.name) -Force
    $upstream = gh api "repos/anchore/$($tool.name)/releases/latest"
    if ($LASTEXITCODE -ne 0) { throw "Cannot discover $($tool.name) updates." }
    $upstream | Set-Content "$output\$($tool.name)-upstream.json"
}
$syft = Join-Path $tools 'syft\syft.exe'
$grype = Join-Path $tools 'grype\grype.exe'
$deps = Get-Content "$publish\PromptSaver.Desktop.deps.json" -Raw | ConvertFrom-Json -AsHashtable
$runtimePacks = @($deps.libraries.Keys | Where-Object {
    $_ -match "^runtimepack\.Microsoft\.(NETCore|WindowsDesktop)\.App\.Runtime\.$RuntimeIdentifier/"
})
if ($runtimePacks.Count -ne 2) { throw 'Both actual bundled runtime pack identities are required.' }
$latestRuntime = & "$PSScriptRoot\Get-SupportedRuntime.ps1" -OutputDirectory "$output\runtime"
$failures = [Collections.Generic.List[string]]::new()
foreach ($pack in $runtimePacks) {
    if (($pack -split '/')[1] -ne $latestRuntime) { $failures.Add("Runtime behind current servicing: $pack; latest $latestRuntime") }
}
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class SqliteInventory {
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate IntPtr VersionFunction();
    public static string Read(string path) {
        IntPtr handle = NativeLibrary.Load(path);
        try {
            var fn = Marshal.GetDelegateForFunctionPointer<VersionFunction>(NativeLibrary.GetExport(handle, "sqlite3_libversion"));
            return Marshal.PtrToStringUTF8(fn());
        } finally { NativeLibrary.Free(handle); }
    }
}
'@
$sqliteVersion = [SqliteInventory]::Read("$publish\e_sqlite3.dll")
if ($sqliteVersion -notmatch '^\d+\.\d+\.\d+$') { throw 'Cannot identify bundled SQLite.' }
& $syft "dir:$publish" -o "cyclonedx-json=$output\sbom.cdx.json" *> "$output\syft.log"
if ($LASTEXITCODE -ne 0) { throw 'Component inventory failed.' }
$bom = Get-Content "$output\sbom.cdx.json" -Raw | ConvertFrom-Json -AsHashtable
if (!$bom.components.Count) { throw 'Empty component inventory.' }
foreach ($pack in $runtimePacks) {
    $name, $version = ($pack -replace '^runtimepack\.', '') -split '/', 2
    $purl = "pkg:nuget/$name@$version"
    if ($purl -notin $bom.components.purl) {
        $bom.components += @{ type = 'framework'; name = $name; version = $version; purl = $purl; 'bom-ref' = $purl }
    }
}
$bom.components += @{
    type = 'library'; name = 'sqlite'; version = $sqliteVersion
    'bom-ref' = "sqlite-native-$RuntimeIdentifier"
    cpe = "cpe:2.3:a:sqlite:sqlite:${sqliteVersion}:*:*:*:*:*:*:*"
    purl = "pkg:generic/sqlite@${sqliteVersion}?arch=$expectedArchitecture"
    hashes = @(@{ alg = 'SHA-256'; content = (Get-FileHash "$publish\e_sqlite3.dll").Hash.ToLowerInvariant() })
}
$files = @(Get-ChildItem $publish -File -Recurse | Sort-Object FullName | ForEach-Object {
    @{
        path = [IO.Path]::GetRelativePath($publish, $_.FullName).Replace('\', '/')
        sha256 = (Get-FileHash $_.FullName).Hash.ToLowerInvariant()
        fileVersion = $_.VersionInfo.FileVersion
    }
})
$bom | ConvertTo-Json -Depth 100 | Set-Content "$output\sbom.cdx.json"
$sqlitePackages = @($deps.libraries.Keys | Where-Object { $_ -match '^SQLitePCLRaw\.lib\.e_sqlite3/' })
if ($sqlitePackages.Count -ne 1) { throw 'Native SQLite package identity is missing or ambiguous.' }
$inventory = @{
    checkedUtc = [datetime]::UtcNow.ToString('o'); runtimeIdentifier = $RuntimeIdentifier
    processArchitecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()
    osArchitecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    runtimePacks = $runtimePacks; latestRuntime = $latestRuntime; sqliteVersion = $sqliteVersion; sqlitePackage = $sqlitePackages[0]
    tools = $versions; files = $files
    limitations = 'Known-advisory matching is not exhaustive. Interactive lifecycle, accessibility and performance qualification remain manual.'
}
$inventory | ConvertTo-Json -Depth 30 | Set-Content "$output\inventory.json"
$env:GRYPE_DB_VALIDATE_AGE = 'true'
$env:GRYPE_DB_MAX_ALLOWED_BUILT_AGE = '120h'
$env:GRYPE_CHECK_FOR_APP_UPDATE = 'false'
& $grype db update *> "$output\grype-db-update.log"
if ($LASTEXITCODE -ne 0) { throw 'Grype advisory database update failed.' }
& $grype db status -o json *> "$output\grype-db-status.json"
if ($LASTEXITCODE -ne 0) { throw 'Grype advisory database health check failed.' }
& $grype "sbom:$output\sbom.cdx.json" --fail-on high -o json --file "$output\grype.json" *> "$output\grype.log"
$rawExit = $LASTEXITCODE
if ($rawExit -notin @(0, 2)) { throw "Raw Grype execution failed (exit $rawExit)." }
$vex = & "$PSScriptRoot\New-SqliteVex.ps1" -Inventory $inventory -OutputDirectory $output
$gateArguments = @()
if ($vex.Eligible) { $gateArguments = @('--vex', $vex.VexPath) }
& $grype "sbom:$output\sbom.cdx.json" @gateArguments --fail-on high -o json --file "$output\grype-gate.json" *> "$output\grype-gate.log"
if ($LASTEXITCODE -ne 0) { $failures.Add("Grype gate failed or found applicable high/critical advisories (exit $LASTEXITCODE).") }
$gate = Get-Content "$output\grype-gate.json" -Raw | ConvertFrom-Json
foreach ($filtered in @($gate.ignoredMatches)) {
    if ($filtered -and ($filtered.vulnerability.id -ne 'CVE-2026-119586' -or
        $filtered.artifact.purl -ne "pkg:generic/sqlite@3.54.0?arch=$expectedArchitecture")) {
        throw 'Unexpected filtered advisory/component; applicability handling requires review.'
    }
}
if ($vex.Eligible) {
    & "$PSScriptRoot\Test-SecurityScripts.ps1" -GrypePath $grype -SbomPath "$output\sbom.cdx.json" -VexPath $vex.VexPath -GateTestOutputDirectory "$output\vex-regression"
}
if ($failures.Count) { throw ($failures -join "`n") }
