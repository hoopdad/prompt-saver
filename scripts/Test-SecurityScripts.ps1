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
} finally {
    if (Test-Path -LiteralPath $testOutput) { Remove-Item -LiteralPath $testOutput -Recurse -Force }
}
Write-Host 'PowerShell syntax and runtime-support policy cases passed.'
