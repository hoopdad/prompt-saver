[CmdletBinding()]
param(
    [string] $Repository = $env:GH_REPO,
    [string] $OutputDirectory = 'artifacts\security\withdrawal',
    [string] $GrypePath
)
# Run only after the latest release has passed its own payload scan.
$ErrorActionPreference = 'Stop'
$output = [IO.Path]::GetFullPath($OutputDirectory)
New-Item $output -ItemType Directory -Force | Out-Null

function Get-PublishedRelease {
    $pages = gh api "repos/$Repository/releases?per_page=100" --paginate --slurp
    if ($LASTEXITCODE -ne 0) { throw 'Cannot list releases.' }
    foreach ($page in ($pages | ConvertFrom-Json -NoEnumerate)) {
        foreach ($release in $page) {
            if (!$release.draft -and !$release.prerelease -and $release.tag_name -match '^v\d+\.\d+\.\d+$') { $release }
        }
    }
}

function Save-ReleaseAsset {
    param($Release, [string] $Name, [string] $Directory)
    $asset = @($Release.assets | Where-Object name -eq $Name)
    if ($asset.Count -ne 1 -or $asset[0].digest -notmatch '^sha256:[a-f0-9]{64}$') { throw "Missing or unverifiable asset: $Name" }
    gh release download $Release.tag_name --repo $Repository --pattern $Name --dir $Directory --clobber
    if ($LASTEXITCODE -ne 0) { throw "Cannot download $Name" }
    $path = Join-Path $Directory $Name
    if ("sha256:$((Get-FileHash $path).Hash.ToLowerInvariant())" -ne $asset[0].digest) { throw "GitHub digest mismatch: $Name" }
    $path
}

function Publish-WithdrawalNotice {
    param($Release, [string] $Version, [string[]] $Advisories, [string] $LatestVersion)
    $title = "Security notice: Prompt Saver $Version has been withdrawn"
    $found = gh issue list --repo $Repository --state all --limit 100 --search "`"$title`" in:title" --json 'number,title,author'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot check existing security notices.' }
    $existing = @($found | ConvertFrom-Json | Where-Object {
        $_.title -eq $title -and $_.author.is_bot -and $_.author.login -in @('app/github-actions', 'github-actions[bot]')
    })
    if ($existing.Count) { return }
    $links = @($Advisories | ForEach-Object {
        if ($_ -like 'CVE-*') { "- [$_](https://nvd.nist.gov/vuln/detail/$_)" } else { "- [$_](https://github.com/advisories/$_)" }
    })
    $digests = @($Release.assets | Where-Object name -like '*.msi' | ForEach-Object { "- ``$($_.name)`` ``$($_.digest)``" })
    $body = @(
        "Prompt Saver $Version includes third-party components with known High or Critical vulnerabilities, so its download is being removed."
        ''
        "**What to do:** install [Prompt Saver $LatestVersion](https://github.com/$Repository/releases/tag/v$LatestVersion) over your current version. Your prompts and settings are kept. Install current Windows updates too, because newer versions use the SQLite component that Windows supplies."
        ''
        'Known vulnerabilities reported for this version:'
        $links
        ''
        'Withdrawn installers:'
        $digests
        ''
        'To be told about updates and security notices, choose **Watch > Custom** on this repository and select **Issues** and **Releases**.'
    ) -join "`n"
    gh issue create --repo $Repository --title $title --body $body | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Cannot publish the security notice; the release was not withdrawn.' }
}

$published = @(Get-PublishedRelease | Sort-Object { [version]$_.tag_name.Substring(1) } -Descending)
$latestTag = gh api "repos/$Repository/releases/latest" --jq .tag_name
if ($LASTEXITCODE -ne 0) { throw 'Cannot discover the latest release.' }
if (!$published.Count -or $published[0].tag_name -ne $latestTag) { throw 'The latest release is not the newest version; refusing to withdraw anything.' }
$superseded = @($published | Select-Object -Skip 1)
$results = [Collections.Generic.List[object]]::new()
$failures = [Collections.Generic.List[string]]::new()
if ($superseded.Count -and !$GrypePath) {
    $GrypePath = (& "$PSScriptRoot\Install-ScanTools.ps1" -Name grype -OutputDirectory $output).path
}
foreach ($release in $superseded) {
    $version = $release.tag_name.Substring(1)
    try {
        $directory = Join-Path $output $release.tag_name
        New-Item $directory -ItemType Directory -Force | Out-Null
        $release | ConvertTo-Json -Depth 20 | Set-Content "$directory\github-release.json"
        $advisories = @(foreach ($rid in @('win-x64', 'win-arm64')) {
            $sbom = Save-ReleaseAsset $release "PromptSaver-$version-$rid.cdx.json" $directory
            $vexName = "PromptSaver-$version-$rid.vex.json"
            $vexArguments = @()
            if ($vexName -in $release.assets.name) { $vexArguments = @('--vex', (Save-ReleaseAsset $release $vexName $directory)) }
            $report = "$directory\grype-$rid.json"
            & $GrypePath "sbom:$sbom" @vexArguments --fail-on high -o json --file $report *> "$directory\grype-$rid.log"
            if ($LASTEXITCODE -notin @(0, 2)) { throw "Grype failed for $rid (exit $LASTEXITCODE)." }
            if ($LASTEXITCODE -eq 2) {
                $severe = @((Get-Content $report -Raw | ConvertFrom-Json).matches.vulnerability | Where-Object severity -in @('High', 'Critical'))
                if (!$severe.Count) { throw "Grype blocked $rid without a High or Critical match." }
                $severe.id
            }
        }) | Sort-Object -Unique
        $action = 'kept'
        if ($advisories) {
            Publish-WithdrawalNotice $release $version $advisories $latestTag.Substring(1)
            # GitHub may refuse to return an immutable release to draft; deleting it is then the only removal.
            $draft = gh api -X PATCH "repos/$Repository/releases/$($release.id)" -F draft=true --jq .draft
            $action = 'drafted'
            if ($LASTEXITCODE -ne 0 -or $draft -ne 'true') {
                gh api -X DELETE "repos/$Repository/releases/$($release.id)"
                if ($LASTEXITCODE -ne 0) { throw 'GitHub refused both draft and deletion.' }
                $action = 'deleted'
            }
            if ($release.id -in @(Get-PublishedRelease).id) { throw 'Release is still published after withdrawal.' }
        }
        $results.Add(@{ version = $version; action = $action; advisories = @($advisories) })
        Write-Host "Prompt Saver ${version}: $action $($advisories -join ', ')"
    } catch {
        $failures.Add("${version}: $($_.Exception.Message)")
    }
}
@{ checkedUtc = [datetime]::UtcNow.ToString('o'); latest = $latestTag; releases = $results; failures = $failures } |
    ConvertTo-Json -Depth 10 | Set-Content "$output\withdrawal.json"
if ($failures.Count) { throw ($failures -join "`n") }
# A clean run can end on Grype's expected nonzero status.
$global:LASTEXITCODE = 0
