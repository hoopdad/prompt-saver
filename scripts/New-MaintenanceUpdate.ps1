[CmdletBinding()]
param(
    [string] $Repository = $env:GH_REPO,
    [string] $Branch = 'automation/maintenance',
    [switch] $ForceRelease
)
# Builds one pull request from green Dependabot updates and, when main's version is not published, a new version.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function Set-Output([string] $Name, $Value) {
    Write-Host "$Name=$Value"
    if ($env:GITHUB_OUTPUT) { "$Name=$Value" | Add-Content $env:GITHUB_OUTPUT }
}
function Read-Lines([scriptblock] $Command, [string] $Failure) {
    $lines = @(& $Command)
    if ($LASTEXITCODE -ne 0) { throw $Failure }
    $lines
}

$active = Read-Lines { gh run list --repo $Repository --workflow release-windows.yml --limit 20 --json status --jq '.[]|select(.status!="completed")|.status' } 'Cannot check running releases.'
if ($active) {
    Write-Host 'A release is already running.'
    Set-Output changed 'false'
    return
}
git fetch --quiet --tags origin main
git switch --quiet --force-create $Branch origin/main
$projectPath = 'src/PromptSaver.Desktop/PromptSaver.Desktop.csproj'
$project = Get-Content $projectPath -Raw
if ($project -notmatch '<VersionPrefix>(\d+\.\d+\.\d+)</VersionPrefix>') { throw 'Cannot read VersionPrefix.' }
$current = [version]$Matches[1]
$published = Read-Lines { gh api "repos/$Repository/releases" --paginate --jq '.[]|select(.draft==false and .prerelease==false)|.tag_name' } 'Cannot list releases.'
$release = $ForceRelease -or "v$current" -notin $published
$required = Read-Lines { gh api "repos/$Repository/rules/branches/main" --jq '.[]|select(.type=="required_status_checks")|.parameters.required_status_checks[].context' } 'Cannot read required checks.'
if (!$required) { throw 'Main has no required checks; refusing to merge automatically.' }
# With several vulnerable packages no single update passes the payload gate, so a release judges them together.
$needed = if ($release) { @('build-and-test') } else { $required }

$json = Read-Lines { gh pr list --repo $Repository --app dependabot --state open --base main --limit 50 --json 'number,title,headRefOid,isDraft,isCrossRepository,statusCheckRollup' } 'Cannot list dependency updates.'
$included = [Collections.Generic.List[string]]::new()
foreach ($update in @($json | ConvertFrom-Json | Sort-Object number)) {
    $passed = @($update.statusCheckRollup | Where-Object conclusion -eq 'SUCCESS').name
    if ($update.isDraft -or $update.isCrossRepository -or @($needed | Where-Object { $_ -notin $passed })) {
        Write-Host "Skipped #$($update.number): required checks have not passed."
        continue
    }
    $before = git rev-parse HEAD
    git fetch --quiet origin $update.headRefOid
    try { git merge --quiet --no-edit $update.headRefOid | Out-Host }
    catch {
        git merge --abort
        Write-Host "Skipped #$($update.number): it conflicts with another update."
        continue
    }
    if (git diff --name-only $before HEAD) { $included.Add("- #$($update.number) $($update.title)") }
}

$version = $null
if ($release) {
    # Tags outlive withdrawn releases, and a version number is never reused.
    $used = @(git tag --list 'v*' | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } | ForEach-Object { [version]$_.Substring(1) }) + $current
    $highest = $used | Sort-Object | Select-Object -Last 1
    $version = "$($highest.Major).$($highest.Minor).$($highest.Build + 1)"
    $bom = [Text.UTF8Encoding]::new($true)
    $plain = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText("$PWD/$projectPath", $project.Replace("<VersionPrefix>$current<", "<VersionPrefix>$version<"), $bom)
    $readme = (Get-Content README.md -Raw) -replace '(PromptSaver-)\d+\.\d+\.\d+(-win-)', "`${1}$version`$2" `
        -replace '(\*\*The )\d+\.\d+\.\d+( installers)', "`${1}$version`$2" -replace '(-Version )\d+\.\d+\.\d+', "`${1}$version"
    [IO.File]::WriteAllText("$PWD/README.md", $readme, $plain)
    $changes = (Get-Content CHANGELOG.md -Raw) -replace "`r`n", "`n"
    $entry = (@("## $version - Automatic security release", '', '- Rebuilt with the current .NET 10 servicing runtime.') + $included) -join "`n"
    $heading = "# Changelog`n`n"
    if (!$changes.StartsWith($heading)) { throw 'Cannot read CHANGELOG.md.' }
    $rest = $changes.Substring($heading.Length)
    # Pending notes belong to the version that ships them.
    $rest = if ($rest.StartsWith("## Unreleased`n`n")) { "`n" + $rest.Substring("## Unreleased`n`n".Length) } else { "`n`n$rest" }
    $changes = $heading + $entry + $rest
    [IO.File]::WriteAllText("$PWD/CHANGELOG.md", $changes, $plain)
    git add -- $projectPath README.md CHANGELOG.md
    git commit --quiet -m "Prepare Prompt Saver $version"
}
if (!(git diff --name-only origin/main HEAD)) {
    Write-Host 'Nothing to update.'
    Set-Output changed 'false'
    return
}

$title = if ($version) { "Automatic security release $version" } else { 'Automatic dependency updates' }
$body = (@(
    'Opened by the Automatic maintenance workflow. It merges only after every required check passes.'
    if ($version) { ''; "Main's version has no published release, so this prepares $version." }
    if ($included.Count) { ''; 'Dependency updates:'; $included }
) -join "`n")
$bodyFile = New-TemporaryFile
$body | Set-Content $bodyFile
$number = Read-Lines { gh pr list --repo $Repository --state open --base main --head $Branch --json number --jq '.[0].number // empty' } 'Cannot find the maintenance pull request.'
if ($number) {
    git push --quiet --force origin "HEAD:refs/heads/$Branch"
    gh pr edit $number --repo $Repository --title $title --body-file $bodyFile | Out-Host
} else {
    git push --quiet --force origin "HEAD:refs/heads/$Branch"
    gh pr create --repo $Repository --base main --head $Branch --title $title --body-file $bodyFile | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Cannot open the maintenance pull request.' }
    $number = Read-Lines { gh pr list --repo $Repository --state open --base main --head $Branch --json number --jq '.[0].number' } 'Cannot find the maintenance pull request.'
    # GitHub holds checks for a pull request opened with the workflow token; a deploy-key push starts them.
    git commit --quiet --allow-empty -m 'Start required checks'
    git push --quiet origin "HEAD:refs/heads/$Branch"
}
Remove-Item $bodyFile
Set-Output changed 'true'
Set-Output number $number
Set-Output head (git rev-parse HEAD)
Set-Output version $version