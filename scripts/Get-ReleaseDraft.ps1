[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string] $Version,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string] $SourceCommit,
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')][string] $Repository = $env:GH_REPO
)
$ErrorActionPreference = 'Stop'
$pagesJson = gh api "repos/$Repository/releases?per_page=100" --paginate --slurp
if ($LASTEXITCODE -ne 0) { throw 'Cannot discover the exact release draft.' }
$pages = $pagesJson | ConvertFrom-Json
$matching = @(foreach ($page in $pages) {
    foreach ($entry in $page) {
        if ($entry.tag_name -eq "v$Version") { $entry }
    }
})
if ($matching.Count -ne 1 -or !$matching[0].draft -or
    $matching[0].target_commitish -ne $SourceCommit -or
    [string]$matching[0].id -notmatch '^[1-9]\d*$') {
    throw 'Expected one exact draft bound to the reviewed source; leave it unpublished for investigation.'
}
$releaseJson = gh api "repos/$Repository/releases/$($matching[0].id)"
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the release draft by numeric identity.' }
$release = $releaseJson | ConvertFrom-Json
if ($release.id -ne $matching[0].id -or !$release.draft -or
    $release.tag_name -ne "v$Version" -or $release.target_commitish -ne $SourceCommit) {
    throw 'Release draft identity changed; leave it unpublished for investigation.'
}
$release
