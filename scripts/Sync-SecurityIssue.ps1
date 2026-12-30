[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Results,
    [string] $EvidenceDirectory
)
$ErrorActionPreference = 'Stop'
$checks = $Results | ConvertFrom-Json
$failed = @($checks.PSObject.Properties | Where-Object { $_.Value.result -ne 'success' } | ForEach-Object Name)
$title = 'Security maintenance requires attention'
$issues = gh issue list --state all --limit 100 --search "`"$title`" in:title" --json number,title,author,state | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Cannot find maintenance issue.' }
$issue = @($issues | Where-Object {
    $_.title -eq $title -and $_.author.is_bot -and
    $_.author.login -in @('app/github-actions', 'github-actions[bot]')
} | Select-Object -First 1)
$url = "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID"
$findings = @(if ($EvidenceDirectory -and (Test-Path -LiteralPath $EvidenceDirectory)) {
    Get-ChildItem $EvidenceDirectory -Recurse -File -Filter grype.json | ForEach-Object {
        foreach ($match in (Get-Content $_.FullName -Raw | ConvertFrom-Json).matches) {
            if ($match.vulnerability.severity -notin @('High', 'Critical')) { continue }
            $versions = $match.vulnerability.fix.versions
            $fix = if ($versions) { "fixed in $($versions -join ', ')" } else { 'no fixed version listed' }
            "- $($match.vulnerability.id) ($($match.vulnerability.severity)): $($match.artifact.name) $($match.artifact.version), $fix"
        }
    }
}) | Sort-Object -Unique
$unpublished = [bool]($EvidenceDirectory -and (Test-Path -LiteralPath $EvidenceDirectory) -and
    (Get-ChildItem $EvidenceDirectory -Recurse -File -Filter no-release.json))
$body = @(
    "Latest check: $url"
    if ($failed.Count) { "Failing/incomplete checks: $($failed -join ', '). Unavailable feeds are failures, not clean scans." }
    if ($unpublished) { 'No release is published, because every earlier one was withdrawn. This issue stays open until a clean version is released.' }
    if ($findings) { ''; 'High/Critical findings in the latest published release:'; $findings }
    ''
    'For a dependency or runtime finding: merge the fix, raise `VersionPrefix`, then run **Protected Windows Release**. If no fix exists, remove or replace the component; the release gate accepts no exceptions. Vulnerable releases are withdrawn by this check even when there is no replacement.'
) -join "`n"
if ($failed.Count -or $unpublished) {
    if ($issue.Count) {
        if ($issue[0].state -eq 'CLOSED') {
            gh issue reopen $issue[0].number
            if ($LASTEXITCODE -ne 0) { throw 'Cannot reopen maintenance issue.' }
        }
        gh issue edit $issue[0].number --body $body
    } else { gh issue create --title $title --body $body }
} elseif ($issue.Count -and $issue[0].state -eq 'OPEN') {
    gh issue close $issue[0].number --comment "All checks passed: $url"
}
if ($LASTEXITCODE -ne 0) { throw 'Maintenance issue update failed.' }
