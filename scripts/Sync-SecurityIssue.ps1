[CmdletBinding()]
param([Parameter(Mandatory)][string] $Results)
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
$body = "Latest check: $url`nFailing/incomplete checks: $($failed -join ', '). Review retained evidence. Unavailable feeds are failures, not clean scans. No release bytes were changed."
if ($failed.Count) {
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
