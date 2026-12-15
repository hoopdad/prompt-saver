[CmdletBinding()]
param(
    [string] $GrypePath,
    [string] $SbomPath,
    [string] $VexPath,
    [string] $GateTestOutputDirectory
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
foreach ($file in Get-ChildItem $PSScriptRoot -Filter *.ps1 -File) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "$($file.Name): $($errors -join '; ')" }
}
$testOutput = Join-Path $root "artifacts\security-script-tests-$([guid]::NewGuid().ToString('N'))"
try {
    foreach ($case in @(
        @{ phase = 'active'; eol = '2999-01-01'; runtime = '10.0.16'; pass = $true },
        @{ phase = 'maintenance'; eol = '2999-01-01'; runtime = '10.0.17'; pass = $true },
        @{ phase = 'eol'; eol = '2999-01-01'; runtime = '10.0.16'; pass = $false },
        @{ phase = 'active'; eol = '2000-01-01'; runtime = '10.0.16'; pass = $false },
        @{ phase = 'active'; eol = '2999-01-01'; runtime = 'bad; command'; pass = $false }
    )) {
        & {
            param($Case, $Output, $Script)
            function Invoke-WebRequest {
                @{
                    Content = @{
                        'support-phase' = $Case.phase
                        'eol-date' = $Case.eol
                        'latest-runtime' = $Case.runtime
                    } | ConvertTo-Json
                    Headers = @{}
                    BaseResponse = @{ RequestMessage = @{ RequestUri = [uri]'https://example.invalid/releases.json' } }
                }
            }
            $savedOutput = $env:GITHUB_OUTPUT
            $env:GITHUB_OUTPUT = $null
            $rejected = $false
            try {
                $version = & $Script -OutputDirectory $Output
                if ($version -ne $Case.runtime) { throw 'Incorrect runtime resolution.' }
            } catch {
                $rejected = $true
                if ($Case.pass) { throw }
            } finally { $env:GITHUB_OUTPUT = $savedOutput }
            if (!$Case.pass -and !$rejected) { throw 'Unsafe runtime metadata was accepted.' }
        } $case $testOutput "$PSScriptRoot\Get-SupportedRuntime.ps1"
    }
    foreach ($case in @(
        @{ login = 'app/github-actions'; bot = $true; state = 'OPEN'; result = 'failure'; operations = 'list,edit' },
        @{ login = 'github-actions[bot]'; bot = $true; state = 'CLOSED'; result = 'failure'; operations = 'list,reopen,edit' },
        @{ login = 'app/github-actions'; bot = $true; state = 'OPEN'; result = 'success'; operations = 'list,close' },
        @{ login = 'app/github-actions'; bot = $false; state = 'OPEN'; result = 'failure'; operations = 'list,create' },
        @{ login = 'unrelated-bot'; bot = $true; state = 'OPEN'; result = 'failure'; operations = 'list,create' }
    )) {
        & {
            param($Case, $Script)
            $issueOperations = [Collections.Generic.List[string]]::new()
            function gh {
                $issueOperations.Add($args[1])
                $global:LASTEXITCODE = 0
                if ($args[1] -eq 'list') {
                    @(@{
                        number = 6; title = 'Security maintenance requires attention'; state = $Case.state
                        author = @{ login = $Case.login; is_bot = $Case.bot }
                    }) | ConvertTo-Json -Depth 10 -AsArray
                }
            }
            & $Script -Results (@{ source = @{ result = $Case.result } } | ConvertTo-Json)
            if (($issueOperations -join ',') -ne $Case.operations) { throw 'Maintenance issue deduplication regression.' }
        } $case "$PSScriptRoot\Sync-SecurityIssue.ps1"
    }
    $releaseWorkflow = Get-Content "$root\.github\workflows\release-windows.yml" -Raw
    $versionStep = [regex]::Match($releaseWorkflow, '(?ms)^          \$version =.*?(?=^      - name: Audit source)').Value
    if (!$versionStep) { throw 'Cannot locate protected version step for wrapper regression.' }
    $versionStep = $versionStep -replace '(?m)^          ', ''
    foreach ($case in @(
        @{ name = 'absent-tag'; tagExit = 1; ghExit = 0; expected = 0 },
        @{ name = 'existing-tag'; tagExit = 0; ghExit = 0; expected = 1 },
        @{ name = 'tag-error'; tagExit = 128; ghExit = 0; expected = 1 },
        @{ name = 'github-error'; tagExit = 1; ghExit = 1; expected = 1 }
    )) {
        $preamble = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[xml] $project = Get-Content .\src\PromptSaver.Desktop\PromptSaver.Desktop.csproj
$env:REQUESTED_VERSION = [string]$project.Project.PropertyGroup.VersionPrefix
$env:GITHUB_SHA = 'fixture-main'
function gh { $global:LASTEXITCODE = $fixtureGhExit; if (!$fixtureGhExit) { 'v0.0.0' } }
function git {
    if ($args[0] -eq 'rev-parse') { $global:LASTEXITCODE = 0; 'fixture-main' }
    else { $global:LASTEXITCODE = $fixtureTagExit }
}
'@
        $child = "`$fixtureTagExit = $($case.tagExit)`n`$fixtureGhExit = $($case.ghExit)`n" +
            "`$env:GITHUB_OUTPUT = '$testOutput\version-$($case.name).txt'`n" +
            $preamble + "`n" + $versionStep +
            "`nif (Test-Path variable:\LASTEXITCODE) { exit `$LASTEXITCODE }"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
        Push-Location $root
        try {
            & (Join-Path $PSHOME 'pwsh.exe') -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded *> "$testOutput\version-$($case.name).log"
            if ($LASTEXITCODE -ne $case.expected) { throw "Protected version wrapper regression: $($case.name)" }
        } finally { Pop-Location }
    }
    foreach ($case in @('exact', 'missing', 'duplicate', 'wrong-target', 'published', 'changed-readback', 'github-error')) {
        & {
            param($Case, $Script)
            $source = 'a' * 40
            $draft = @{ id = 777; draft = $true; tag_name = 'v1.0.1'; target_commitish = $source; assets = @() }
            $entries = @($draft)
            switch ($Case) {
                'missing' { $entries = @() }
                'duplicate' { $entries = @($draft, $draft) }
                'wrong-target' { $draft.target_commitish = 'b' * 40 }
                'published' { $draft.draft = $false }
            }
            $calls = [Collections.Generic.List[string]]::new()
            function gh {
                $calls.Add($args[1])
                $global:LASTEXITCODE = 0
                if ($Case -eq 'github-error') { $global:LASTEXITCODE = 1; return }
                if ($args[1] -eq 'repos/fixture/repo/releases?per_page=100') {
                    $entriesJson = ConvertTo-Json -InputObject $entries -Depth 10 -Compress
                    "[[],$entriesJson]"
                } elseif ($args[1] -eq 'repos/fixture/repo/releases/777') {
                    if ($Case -eq 'changed-readback') { $draft.target_commitish = 'b' * 40 }
                    $draft | ConvertTo-Json -Depth 10
                } else { throw 'Draft readback must use the discovered numeric release ID, not the unpublished tag endpoint.' }
            }
            $rejected = $false
            try {
                $release = & $Script -Version '1.0.1' -SourceCommit $source -Repository 'fixture/repo'
                if ($release.id -ne 777 -or $calls.Count -ne 2) { throw 'Incorrect release-draft discovery.' }
            } catch {
                $rejected = $true
                if ($Case -eq 'exact') { throw }
            }
            if ($Case -ne 'exact' -and !$rejected) { throw "Unsafe draft accepted: $Case" }
        } $case "$PSScriptRoot\Get-ReleaseDraft.ps1"
    }
    $publishFixture = Join-Path $testOutput 'publish'
    New-Item $publishFixture -ItemType Directory -Force | Out-Null
    foreach ($name in @('PromptSaver.Desktop.exe', 'e_sqlite3.dll', 'LICENSE.txt')) {
        Set-Content (Join-Path $publishFixture $name) 'fixture'
    }
    & "$PSScriptRoot\Generate-WixFiles.ps1" -PublishDirectory $publishFixture -OutputFile "$testOutput\Files.wxs"
    [xml] $harvest = Get-Content "$testOutput\Files.wxs"
    $sqlite = $harvest.SelectSingleNode("//*[local-name()='File' and @Name='e_sqlite3.dll']")
    $exe = $harvest.SelectSingleNode("//*[local-name()='File' and @Name='PromptSaver.Desktop.exe']")
    if (!$sqlite -or !$exe -or $sqlite.CompanionFile -ne $exe.Id -or
        $sqlite.ParentNode -ne $exe.ParentNode -or $sqlite.KeyPath -eq 'yes') {
        throw 'SQLite must use application companion versioning without a fabricated resource language.'
    }
    foreach ($case in @(
        @{ policy = 'Unsigned'; status = 'NotSigned'; timestamp = $false; matching = $true; pass = $true },
        @{ policy = 'Unsigned'; status = 'UnknownError'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'NotSigned'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $true; matching = $true; pass = $true },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $true; matching = $false; pass = $false }
    )) {
        & {
            param($Case, $Script)
            function Get-AuthenticodeSignature {
                @{
                    Status = $Case.status
                    TimeStamperCertificate = $(if ($Case.timestamp) { @{ Thumbprint = 'timestamp' } })
                    SignerCertificate = @{ Thumbprint = $(if ($Case.matching -or $args[0] -eq 'fixture.msi') { 'same' } else { 'different' }) }
                }
            }
            $rejected = $false
            try {
                $evidence = & $Script -Installer 'fixture.msi' -Executable 'fixture.exe' -Policy $Case.policy
                if ($evidence.policy -ne $Case.policy) { throw 'Incorrect signing evidence.' }
            } catch {
                $rejected = $true
                if ($Case.pass) { throw }
            }
            if (!$Case.pass -and !$rejected) { throw 'Unsafe signing mode downgrade or invalid signature accepted.' }
        } $case "$PSScriptRoot\Get-ReleaseSignatureEvidence.ps1"
    }
    $sourceFixture = Join-Path $testOutput 'src'
    $storageFixture = Join-Path $sourceFixture 'PromptSaver.Infrastructure\Storage'
    New-Item $storageFixture -ItemType Directory -Force | Out-Null
    Copy-Item "$root\src\PromptSaver.Infrastructure\Storage\SqliteDatabase.cs" $storageFixture
    foreach ($case in @('x64', 'arm64', 'version', 'hash', 'package', 'shell', 'unknown-exe', 'source')) {
        $rid = if ($case -eq 'arm64') { 'win-arm64' } else { 'win-x64' }
        $hash = if ($case -eq 'arm64') { 'e3d17b136b58e9e3f768f97ddb406cff3595632126371ad97546be368603bff6' } else { 'b082e8a72ad4ce908234eac970b09b7d328d16157cec34a3ebccfd9dfe2221c6' }
        $inventory = @{
            runtimeIdentifier = $rid; sqliteVersion = '3.54.0'; sqlitePackage = 'SQLitePCLRaw.lib.e_sqlite3/2.1.14'
            files = @(@{ path = 'e_sqlite3.dll'; sha256 = $hash }, @{ path = 'createdump.exe' }, @{ path = 'PromptSaver.Desktop.exe' })
        }
        switch ($case) {
            'version' { $inventory.sqliteVersion = '3.53.3' }
            'hash' { $inventory.files[0].sha256 = '0' * 64 }
            'package' { $inventory.sqlitePackage = 'SQLitePCLRaw.lib.e_sqlite3/2.1.12' }
            'shell' { $inventory.files += @{ path = 'sqlite3.exe' } }
            'unknown-exe' { $inventory.files += @{ path = 'unknown.exe' } }
            'source' { Set-Content "$sourceFixture\NewCli.cs" 'Process.Start("sqlite3.exe");' }
        }
        $result = & "$PSScriptRoot\New-SqliteVex.ps1" -Inventory $inventory -SourceDirectory $sourceFixture -OutputDirectory "$testOutput\vex"
        if ($result.Eligible -ne ($case -in @('x64', 'arm64'))) { throw "VEX scope regression: $case" }
        if ($result.Eligible) {
            $vex = Get-Content $result.VexPath -Raw | ConvertFrom-Json
            if ($vex.statements.Count -ne 1 -or $vex.statements[0].vulnerability.name -ne 'CVE-2026-119586' -or
                $vex.statements[0].products[0].'@id' -ne "pkg:generic/sqlite@3.54.0?arch=$($rid.Substring(4))") {
                throw 'VEX must identify only the reviewed CVE and exact architecture/version.'
            }
        } elseif (Test-Path -LiteralPath $result.VexPath) { throw 'Out-of-scope VEX must not survive a changed payload.' }
    }
    if ($GrypePath -or $SbomPath -or $VexPath) {
        if (!$GrypePath -or !$SbomPath -or !$VexPath -or !$GateTestOutputDirectory) { throw 'Native VEX gate tests require all tool/evidence paths.' }
        New-Item $GateTestOutputDirectory -ItemType Directory -Force | Out-Null
        $negative = Get-Content $SbomPath -Raw | ConvertFrom-Json -AsHashtable
        $negative.components += @{
            type = 'framework'; name = 'Microsoft.NETCore.App.Runtime.win-x64'; version = '10.0.12'
            purl = 'pkg:nuget/Microsoft.NETCore.App.Runtime.win-x64@10.0.12'
            'bom-ref' = 'synthetic-negative-control-not-shipped'
        }
        $negative | ConvertTo-Json -Depth 100 | Set-Content "$GateTestOutputDirectory\synthetic-negative-control.cdx.json"
        & $GrypePath "sbom:$GateTestOutputDirectory\synthetic-negative-control.cdx.json" --vex $VexPath --fail-on high -o json --file "$GateTestOutputDirectory\synthetic-negative-gate.json" *> "$GateTestOutputDirectory\synthetic-negative-gate.log"
        if ($LASTEXITCODE -ne 2) { throw 'VEX must not allow a different known high/critical advisory.' }
        $negativeGate = Get-Content "$GateTestOutputDirectory\synthetic-negative-gate.json" -Raw | ConvertFrom-Json
        if ('GHSA-xgmw-vgg5-rr4v' -notin $negativeGate.matches.vulnerability.id -or
            @($negativeGate.ignoredMatches | Where-Object { $_.vulnerability.id -ne 'CVE-2026-119586' }).Count) {
            throw 'Unexpected cross-advisory VEX filtering.'
        }
    }
} finally {
    if (Test-Path -LiteralPath $testOutput) { Remove-Item -LiteralPath $testOutput -Recurse -Force }
}
Write-Host 'PowerShell syntax, runtime support, issue deduplication, MSI harvesting, signing and exact VEX scope cases passed.'
# The successful negative control consumed Grype's expected nonzero status.
exit 0
