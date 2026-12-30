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
$tools = @(& "$PSScriptRoot\Install-ScanTools.ps1" -Name syft, grype -OutputDirectory $output)
$syft = ($tools | Where-Object name -eq 'syft').path
$grype = ($tools | Where-Object name -eq 'grype').path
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
# Releases before 1.0.3 bundled SQLite; later ones use the winsqlite3.dll that Windows services.
$nativeSqlite = @(Get-ChildItem $publish -File -Recurse | Where-Object Name -match '^(e_|win)?sqlite3\w*\.dll$')
if ($nativeSqlite.Count -gt 1) { throw 'Ambiguous native SQLite payload.' }
$sqliteSource = 'Windows winsqlite3.dll (not shipped)'
if ($nativeSqlite.Count) {
    $sqliteSource = [SqliteInventory]::Read($nativeSqlite[0].FullName)
    if ($sqliteSource -notmatch '^\d+\.\d+\.\d+$') { throw 'Cannot identify bundled SQLite.' }
}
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
if ($nativeSqlite.Count) {
    $bom.components += @{
        type = 'library'; name = 'sqlite'; version = $sqliteSource
        'bom-ref' = "sqlite-native-$RuntimeIdentifier"
        cpe = "cpe:2.3:a:sqlite:sqlite:${sqliteSource}:*:*:*:*:*:*:*"
        purl = "pkg:generic/sqlite@${sqliteSource}?arch=$expectedArchitecture"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-FileHash $nativeSqlite[0].FullName).Hash.ToLowerInvariant() })
    }
}
$files = @(Get-ChildItem $publish -File -Recurse | Sort-Object FullName | ForEach-Object {
    @{
        path = [IO.Path]::GetRelativePath($publish, $_.FullName).Replace('\', '/')
        sha256 = (Get-FileHash $_.FullName).Hash.ToLowerInvariant()
        fileVersion = $_.VersionInfo.FileVersion
    }
})
$bom | ConvertTo-Json -Depth 100 | Set-Content "$output\sbom.cdx.json"
$inventory = @{
    checkedUtc = [datetime]::UtcNow.ToString('o'); runtimeIdentifier = $RuntimeIdentifier
    processArchitecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()
    osArchitecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    runtimePacks = $runtimePacks; latestRuntime = $latestRuntime; sqlite = $sqliteSource
    tools = @($tools | Select-Object name, version, sha256); files = $files
    limitations = 'Known-advisory matching is not exhaustive. Interactive lifecycle, accessibility and performance qualification remain manual.'
}
$inventory | ConvertTo-Json -Depth 30 | Set-Content "$output\inventory.json"
& $grype "sbom:$output\sbom.cdx.json" --fail-on high -o json --file "$output\grype.json" *> "$output\grype.log"
if ($LASTEXITCODE -notin @(0, 2)) { throw "Grype execution failed (exit $LASTEXITCODE)." }
if ($LASTEXITCODE -eq 2) { $failures.Add('Grype found high/critical advisories; see grype.json.') }
$filtered = (Get-Content "$output\grype.json" -Raw | ConvertFrom-Json).ignoredMatches
if ($filtered) { throw 'Unexpected filtered advisory; this gate allows no exceptions.' }
# Prove the scanner still blocks a component with a known High advisory.
$control = Get-Content "$output\sbom.cdx.json" -Raw | ConvertFrom-Json -AsHashtable
$control.components += @{
    type = 'framework'; name = 'Microsoft.NETCore.App.Runtime.win-x64'; version = '10.0.12'
    purl = 'pkg:nuget/Microsoft.NETCore.App.Runtime.win-x64@10.0.12'
    'bom-ref' = 'synthetic-negative-control-not-shipped'
}
$controlOutput = "$output\negative-control"
New-Item $controlOutput -ItemType Directory -Force | Out-Null
$control | ConvertTo-Json -Depth 100 | Set-Content "$controlOutput\synthetic.cdx.json"
& $grype "sbom:$controlOutput\synthetic.cdx.json" --fail-on high -o json --file "$controlOutput\result.json" *> "$controlOutput\grype.log"
if ($LASTEXITCODE -ne 2 -or 'GHSA-xgmw-vgg5-rr4v' -notin (Get-Content "$controlOutput\result.json" -Raw | ConvertFrom-Json).matches.vulnerability.id) {
    throw 'Negative control failed: the scanner did not block a known high/critical advisory.'
}
if ($failures.Count) { throw ($failures -join "`n") }
# The negative control consumed Grype's expected nonzero status.
$global:LASTEXITCODE = 0
