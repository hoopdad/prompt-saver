[CmdletBinding()]
param(
    [Parameter(Mandatory)][hashtable] $Inventory,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [string] $SourceDirectory = (Join-Path (Split-Path $PSScriptRoot) 'src')
)
$ErrorActionPreference = 'Stop'
New-Item $OutputDirectory -ItemType Directory -Force | Out-Null
$nativeHashes = @{
    'win-x64' = 'b082e8a72ad4ce908234eac970b09b7d328d16157cec34a3ebccfd9dfe2221c6'
    'win-arm64' = 'e3d17b136b58e9e3f768f97ddb406cff3595632126371ad97546be368603bff6'
}
$reasons = [Collections.Generic.List[string]]::new()
$native = @($Inventory.files | Where-Object path -eq 'e_sqlite3.dll')
if ($Inventory.sqliteVersion -ne '3.54.0' -or
    $Inventory.sqlitePackage -ne 'SQLitePCLRaw.lib.e_sqlite3/2.1.14') {
    $reasons.Add('Component version/package is outside the reviewed scope.')
}
if (!$nativeHashes.ContainsKey($Inventory.runtimeIdentifier) -or $native.Count -ne 1 -or
    $native[0].sha256 -ne $nativeHashes[$Inventory.runtimeIdentifier]) {
    $reasons.Add('Native bytes do not match the reviewed restored upstream asset for this architecture.')
}
$executables = @($Inventory.files | Where-Object path -Match '(?i)\.exe$' | ForEach-Object path | Sort-Object)
if (Compare-Object @('createdump.exe', 'PromptSaver.Desktop.exe') $executables) {
    $reasons.Add('Executable inventory changed; CLI absence requires review.')
}
$storage = Join-Path $SourceDirectory 'PromptSaver.Infrastructure\Storage\SqliteDatabase.cs'
$sourceHash = $null
if (Test-Path -LiteralPath $storage) {
    $text = [IO.File]::ReadAllText($storage).Replace("`r`n", "`n")
    $sourceHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).ToLowerInvariant()
}
if ($sourceHash -ne '688a76493e365ea78c013383c737f498cf4fd64bafa4bed6df5c4189ddcd81e0') {
    $reasons.Add('Reviewed in-process SQLite integration changed or is absent; re-evaluate applicability.')
}
$codeFiles = @(Get-ChildItem $SourceDirectory -Filter *.cs -Recurse -File |
    Where-Object { $_.FullName -notmatch '[\\/](bin|obj)[\\/]' })
if (!$codeFiles.Count -or @($codeFiles | Select-String -Pattern '\bProcess\b|ProcessStartInfo|ShellExecute|\.recover\b|sqlite3\.exe|System\.Management\.Automation').Count) {
    $reasons.Add('Source no longer establishes the reviewed library-only execution path.')
}
$eligible = $reasons.Count -eq 0
$purl = "pkg:generic/sqlite@3.54.0?arch=$($Inventory.runtimeIdentifier.Substring(4))"
@{
    eligible = $eligible; reasons = @($reasons)
    componentPurl = $purl; nativeFiles = $native; executables = $executables
    reviewedSourceSha256 = $sourceHash
    upstreamPackage = 'pkg:nuget/SQLitePCLRaw.lib.e_sqlite3@2.1.14'
    lockedPackageContentHash = 'h32f78UhMGzr3l2kO8t1+qp7ItqfbmyAFTLjBHqL13/kNeKOR6K6FhOQe/gOzlHnUSFAYNUt3JoVPAEjFRIB9g=='
} | ConvertTo-Json -Depth 20 | Set-Content "$OutputDirectory\sqlite-applicability.json"
$vexPath = Join-Path $OutputDirectory 'sqlite-cli.openvex.json'
if (Test-Path -LiteralPath $vexPath) { Remove-Item -LiteralPath $vexPath }
if ($eligible) {
    @{
        '@context' = 'https://openvex.dev/ns/v0.2.0'
        '@id' = "https://github.com/hoopdad/prompt-saver/vex/sqlite-cli/3.54.0/$($Inventory.runtimeIdentifier)/$($native[0].sha256)"
        author = 'https://github.com/hoopdad/prompt-saver'
        timestamp = [datetime]::UtcNow.ToString('o')
        version = 1
        statements = @(@{
            vulnerability = @{ name = 'CVE-2026-119586' }
            products = @(@{ '@id' = $purl; hashes = @{ 'sha-256' = $native[0].sha256 } })
            status = 'not_affected'
            justification = 'vulnerable_code_not_present'
            impact_statement = 'The exact upstream e_sqlite3.dll library bytes are shipped without the SQLite CLI or its .recover/.shell/.system command interpreter. Executable inventory and reviewed in-process source integration were checked. This is not a risk acceptance for a shipped vulnerable component.'
            status_notes = 'CNA: https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/2026/119xxx/CVE-2026-119586.json ; SQLite library versus CLI: https://sqlite.org/cli.html#sqlite_command_line_program_versus_the_sqlite_library ; exact architecture, hashes and source evidence: sqlite-applicability.json'
        })
    } | ConvertTo-Json -Depth 30 | Set-Content $vexPath
}
[pscustomobject]@{ Eligible = $eligible; VexPath = $vexPath }
