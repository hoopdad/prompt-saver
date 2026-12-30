[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('win-x64', 'win-arm64')][string] $RuntimeIdentifier,
    [string] $OutputDirectory = 'artifacts\security\released'
)
$ErrorActionPreference = 'Stop'
$output = [IO.Path]::GetFullPath($OutputDirectory)
New-Item $output -ItemType Directory -Force | Out-Null
$publishedTags = @(gh api "repos/$env:GH_REPO/releases" --paginate --jq '.[]|select(.draft==false and .prerelease==false)|.tag_name')
if ($LASTEXITCODE -ne 0) { throw 'Cannot list published releases.' }
if (!$publishedTags.Count) {
    @{ checkedUtc = [datetime]::UtcNow.ToString('o'); published = 0 } | ConvertTo-Json | Set-Content "$output\no-release.json"
    Write-Host 'No release is published, so no installer is being distributed.'
    return
}
$releaseJson = gh api "repos/$env:GH_REPO/releases/latest"
if ($LASTEXITCODE -ne 0) { throw 'Cannot discover latest supported published release.' }
$releaseJson | Set-Content "$output\github-release.json"
$release = $releaseJson | ConvertFrom-Json
if ($release.tag_name -notmatch '^v(\d+\.\d+\.\d+)$') { throw 'Unsupported release version format.' }
$version = $Matches[1]
$installerName = "PromptSaver-$version-$RuntimeIdentifier.msi"
$names = @($installerName, 'SHA256SUMS.txt')
foreach ($name in $names) {
    $asset = @($release.assets | Where-Object name -eq $name)
    if ($asset.Count -ne 1 -or $asset[0].digest -notmatch '^sha256:[a-f0-9]{64}$') { throw "Missing or unverifiable asset: $name" }
    gh release download $release.tag_name --repo $env:GH_REPO --pattern $name --dir $output
    if ($LASTEXITCODE -ne 0) { throw "Cannot download $name" }
    if ("sha256:$((Get-FileHash "$output\$name").Hash.ToLowerInvariant())" -ne $asset[0].digest) { throw "GitHub digest mismatch: $name" }
}
$seen = @()
foreach ($line in Get-Content "$output\SHA256SUMS.txt") {
    $hash, $name = $line -split '  ', 2
    if ($name -notmatch '^[A-Za-z0-9._-]+$' -or $hash -notmatch '^[a-f0-9]{64}$' -or $name -in $seen) { throw 'Invalid checksum manifest.' }
    $seen += $name
    $asset = @($release.assets | Where-Object name -eq $name)
    if ($asset.Count -ne 1 -or $asset[0].digest -ne "sha256:$hash") { throw "Manifest/GitHub digest disagreement: $name" }
    if ($name -eq $installerName -and (Get-FileHash "$output\$name").Hash.ToLowerInvariant() -ne $hash) { throw 'Installer checksum mismatch.' }
}
if ($installerName -notin $seen) { throw 'Release checksum omitted installer.' }
& "$PSScriptRoot\Test-InstallerPayload.ps1" -Installer "$output\$installerName" -RuntimeIdentifier $RuntimeIdentifier -OutputDirectory "$output\payload"
