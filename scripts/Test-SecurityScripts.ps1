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
} finally {
    if (Test-Path -LiteralPath $testOutput) { Remove-Item -LiteralPath $testOutput -Recurse -Force }
}
Write-Host 'PowerShell syntax, runtime support, issue deduplication, MSI harvesting and signing policy cases passed.'
