[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Head,
    [Parameter(Mandatory)][int] $Number,
    [string] $Repository = $env:GH_REPO,
    [string] $EvidenceDirectory = 'evidence',
    [int] $TimeoutMinutes = 75,
    [int] $PollSeconds = 30,
    [int] $MaximumAttempts = 3
)
# Reports whether every required check passed and, if a known vulnerability blocked it, whether a redesign may be tried.
$ErrorActionPreference = 'Stop'
function Set-Output([string] $Name, $Value) {
    Write-Host "$Name=$Value"
    if ($env:GITHUB_OUTPUT) { "$Name=$Value" | Add-Content $env:GITHUB_OUTPUT }
}
$required = @(gh api "repos/$Repository/rules/branches/main" --jq '.[]|select(.type=="required_status_checks")|.parameters.required_status_checks[].context')
if ($LASTEXITCODE -ne 0 -or !$required.Count) { throw 'Cannot read required checks.' }
$deadline = [datetime]::UtcNow.AddMinutes($TimeoutMinutes)
while ($true) {
    $json = gh api "repos/$Repository/commits/$Head/check-runs?per_page=100" --jq '[.check_runs[]|select(.app.slug=="github-actions")|{name,status,conclusion}]'
    if ($LASTEXITCODE -eq 0) {
        $checks = @($json | ConvertFrom-Json | Where-Object name -in $required)
        $done = @($checks | Where-Object status -eq 'completed')
        if (!@($required | Where-Object { $_ -notin $done.name })) { break }
    }
    if ([datetime]::UtcNow -ge $deadline) { throw 'Required checks did not finish in time.' }
    Start-Sleep $PollSeconds
}
$failed = @($done | Where-Object conclusion -ne 'success' | ForEach-Object name | Sort-Object -Unique)
if (!$failed.Count) {
    Set-Output passed 'true'
    Set-Output redesign 'false'
    return
}
Write-Host "Failed checks: $($failed -join ', ')"
Set-Output passed 'false'

New-Item $EvidenceDirectory -ItemType Directory -Force | Out-Null
$runs = @(gh run list --repo $Repository --commit $Head --limit 20 --json databaseId --jq '.[].databaseId')
if ($LASTEXITCODE -ne 0) { throw 'Cannot find the failed runs.' }
foreach ($run in $runs) {
    # Runs without matching artifacts make this command fail, which is expected.
    gh run download $run --repo $Repository --dir "$EvidenceDirectory/$run" --pattern 'candidate-diagnostics-*' --pattern 'source-security-evidence' *> $null
}
$found = @(
    foreach ($file in Get-ChildItem $EvidenceDirectory -Recurse -File -Filter grype.json) {
        foreach ($match in (Get-Content $file.FullName -Raw | ConvertFrom-Json).matches) {
            if ($match.vulnerability.severity -in @('High', 'Critical')) { "$($match.vulnerability.id) in $($match.artifact.name) $($match.artifact.version)" }
        }
    }
    foreach ($file in Get-ChildItem $EvidenceDirectory -Recurse -File -Filter '*-audit.json') {
        foreach ($framework in (Get-Content $file.FullName -Raw | ConvertFrom-Json).projects.frameworks) {
            foreach ($package in @($framework.topLevelPackages) + @($framework.transitivePackages)) {
                foreach ($finding in @($package.vulnerabilities)) {
                    if ($finding.severity -in @('High', 'Critical')) { "$(($finding.advisoryurl -split '/')[-1]) in $($package.id) $($package.resolvedVersion)" }
                }
            }
        }
    }
)
# These strings reach an AI prompt, so only plain identifiers are kept.
$findings = @($found | Where-Object { $_ -cmatch '^[A-Za-z0-9 ._+/-]{1,200}$' } | Sort-Object -Unique)
$redesign = $false
if ($findings.Count) {
    $marker = "Redesign attempted for: $($findings -join '; ')"
    $bodies = gh pr view $Number --repo $Repository --json comments --jq '[.comments[]|select(.author.login=="github-actions")|.body]'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read earlier redesign attempts.' }
    $redesign = @($bodies | ConvertFrom-Json | Where-Object { $_ -eq $marker }).Count -lt $MaximumAttempts
    $marker | Set-Content "$EvidenceDirectory/marker.txt"
    $findings | Set-Content "$EvidenceDirectory/findings.txt"
    $findings | Out-Host
}
Set-Output redesign "$redesign".ToLowerInvariant()