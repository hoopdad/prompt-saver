[CmdletBinding()]
param(
    [Parameter(Mandatory)][int] $Number,
    [Parameter(Mandatory)][string] $Head,
    [string] $Version,
    [string] $Repository = $env:GH_REPO,
    [int] $TimeoutMinutes = 150,
    [int] $PollSeconds = 30
)
# Merges the checked commit and, for a new version, publishes it and tells people who follow a withdrawal notice.
$ErrorActionPreference = 'Stop'
function Invoke-Gh([string] $Failure, [string[]] $Arguments) {
    $output = gh @Arguments
    if ($LASTEXITCODE -ne 0) { throw $Failure }
    $output
}
Invoke-Gh 'GitHub refused the merge.' @('pr', 'merge', $Number, '--repo', $Repository, '--squash', '--match-head-commit', $Head) | Out-Host
if (!$Version) { return }

$main = Invoke-Gh 'Cannot read main.' @('api', "repos/$Repository/commits/main", '--jq', '.sha')
$started = [datetime]::UtcNow.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ssZ')
Invoke-Gh 'Cannot start the release.' @('workflow', 'run', 'release-windows.yml', '--repo', $Repository, '--ref', 'main', '-f', "version=$Version", '-f', 'sign=false') | Out-Host
$deadline = [datetime]::UtcNow.AddMinutes($TimeoutMinutes)
do {
    Start-Sleep $PollSeconds
    $json = gh run list --repo $Repository --workflow release-windows.yml --commit $main --created ">=$started" --limit 1 --json 'databaseId,status,conclusion'
    $run = if ($LASTEXITCODE -eq 0) { @($json | ConvertFrom-Json)[0] }
    if ([datetime]::UtcNow -ge $deadline) { throw 'The release did not finish in time.' }
} until ($run.status -eq 'completed')
if ($run.conclusion -ne 'success') { throw "Release run $($run.databaseId) ended with $($run.conclusion)." }
$tag = Invoke-Gh 'Cannot confirm the release.' @('api', "repos/$Repository/releases/latest", '--jq', '.tag_name')
if ($tag -ne "v$Version") { throw "Latest is $tag, not v$Version." }

$notices = Invoke-Gh 'Cannot list security notices.' @('issue', 'list', '--repo', $Repository, '--state', 'open', '--limit', '100', '--app', 'github-actions', '--search', '"Security notice: Prompt Saver" in:title', '--json', 'number,title,body')
foreach ($notice in @($notices | ConvertFrom-Json)) {
    if ($notice.title -notmatch '^Security notice: Prompt Saver \d+\.\d+\.\d+ has been withdrawn$' -or $notice.body -notmatch 'no fixed version is available yet') { continue }
    $comment = "A fixed version is available: install [Prompt Saver $Version](https://github.com/$Repository/releases/tag/v$Version). If you have 1.0.4 or older, uninstall it first; otherwise install over your current version. Your prompts and settings are kept."
    Invoke-Gh "Cannot update notice $($notice.number)." @('issue', 'close', $notice.number, '--repo', $Repository, '--comment', $comment) | Out-Host
}
Invoke-Gh 'Cannot start the final security check.' @('workflow', 'run', 'security.yml', '--repo', $Repository, '--ref', 'main') | Out-Host