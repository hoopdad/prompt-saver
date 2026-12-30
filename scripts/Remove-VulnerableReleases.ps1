[CmdletBinding()]
param(
    [string] $Repository = $env:GH_REPO,
    [string] $OutputDirectory = 'artifacts\security\withdrawal',
    [string] $GrypePath
)
# Every published release is judged on its own scan, even when no fixed version exists to replace it.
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
    param($Release, [string] $Version, [string[]] $Advisories, [string] $Replacement)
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
    $advice = if ($Replacement) {
        "**What to do:** install [Prompt Saver $Replacement](https://github.com/$Repository/releases/tag/v$Replacement). If you have 1.0.4 or older and are moving to a newer version, uninstall it first; otherwise install over your current version. Your prompts and settings are kept. Install current Windows updates too, because newer versions use the SQLite component that Windows supplies."
    } else {
        "**What to do:** no fixed version is available yet. Your installed copy keeps working, but it contains these vulnerabilities; decide whether to keep using it until a fixed version appears on the [Releases page](https://github.com/$Repository/releases)."
    }
    $body = @(
        "Prompt Saver $Version includes third-party components with known High or Critical vulnerabilities, so its download is being removed."
        ''
        $advice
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

$published = @(Get-PublishedRelease | Sort-Object { [version]$_.tag_name.Substring(1) })
$results = [Collections.Generic.List[object]]::new()
$failures = [Collections.Generic.List[string]]::new()
if ($published.Count -and !$GrypePath) {
    $GrypePath = (& "$PSScriptRoot\Install-ScanTools.ps1" -Name grype -OutputDirectory $output).path
}
$scans = @(foreach ($release in $published) {
    $version = $release.tag_name.Substring(1)
    try {
        $directory = Join-Path $output $release.tag_name
        New-Item $directory -ItemType Directory -Force | Out-Null
        $release | ConvertTo-Json -Depth 20 | Set-Content "$directory\github-release.json"
        $advisories = @(@(foreach ($rid in @('win-x64', 'win-arm64')) {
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
        }) | Sort-Object -Unique)
        [pscustomobject]@{ release = $release; version = $version; advisories = $advisories }
    } catch {
        $failures.Add("${version}: $($_.Exception.Message)")
    }
})
# Oldest first, so GitHub never promotes an older vulnerable release to Latest.
foreach ($scan in $scans) {
    $release = $scan.release
    $version = $scan.version
    try {
        $action = 'kept'
        if ($scan.advisories.Count) {
            $replacement = @($scans | Where-Object { !$_.advisories.Count -and [version]$_.version -gt [version]$version }) | Select-Object -Last 1
            Publish-WithdrawalNotice $release $version $scan.advisories $replacement.version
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
        $results.Add(@{ version = $version; action = $action; advisories = $scan.advisories })
        Write-Host "Prompt Saver ${version}: $action $($scan.advisories -join ', ')"
    } catch {
        $failures.Add("${version}: $($_.Exception.Message)")
    }
}
@{ checkedUtc = [datetime]::UtcNow.ToString('o'); releases = $results; failures = $failures } |
    ConvertTo-Json -Depth 10 | Set-Content "$output\withdrawal.json"
if ($failures.Count) { throw ($failures -join "`n") }
# A clean run can end on Grype's expected nonzero status.
$global:LASTEXITCODE = 0
