[CmdletBinding()]
param(
    [string] $OutputDirectory = 'artifacts\security\source',
    [string] $NuGetServiceIndex
)
$ErrorActionPreference = 'Stop'
New-Item $OutputDirectory -ItemType Directory -Force | Out-Null
$output = [IO.Path]::GetFullPath($OutputDirectory)
$failures = [Collections.Generic.List[string]]::new()
dotnet --info *> "$output\dotnet-info.log"
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect .NET SDK.' }
$sources = dotnet nuget list source --format short
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect configured NuGet sources.' }
$sources | Set-Content "$output\nuget-sources.log"
if (!$NuGetServiceIndex) {
    $remoteSources = @($sources | Where-Object { $_ -match '^E\s+https://' } |
        ForEach-Object { ($_ -split '\s+', 2)[1] })
    if ($remoteSources.Count -ne 1) { throw 'Specify an approved configured NuGet service index when multiple or no HTTPS feeds are enabled.' }
    $NuGetServiceIndex = $remoteSources[0]
}
$index = Invoke-RestMethod $NuGetServiceIndex
$resource = @($index.resources | Where-Object { $_.'@type' -eq 'VulnerabilityInfo/6.7.0' })
if ($resource.Count -ne 1) { throw 'Configured NuGet feed has no vulnerability resource.' }
$pages = Invoke-RestMethod $resource[0].'@id'
if (!$pages.Count) { throw 'Empty NuGet vulnerability index.' }
$health = @()
$advisoryData = @()
$count = 0
$completePages = 0
foreach ($page in $pages) {
    $response = Invoke-WebRequest $page.'@id'
    $advisories = $response.Content | ConvertFrom-Json -AsHashtable
    if ($advisories -isnot [Collections.IDictionary]) { throw 'Invalid NuGet advisory page.' }
    $count += $advisories.Count
    if ($page.'@name' -eq 'base') {
        if (!$advisories.Count) { throw 'NuGet complete advisory base is empty.' }
        $completePages++
    }
    $advisoryData += $advisories
    $health += @{
        url = $page.'@id'; updated = $page.'@updated'; packages = $advisories.Count
        retrievedUtc = [datetime]::UtcNow.ToString('o')
        httpDate = $response.Headers.Date; etag = $response.Headers.ETag
        lastModified = $response.Headers.'Last-Modified'
    }
}
# An empty delta is legitimate; the complete dataset must contain advisories.
if (!$count -or !$completePages) { throw 'Missing complete NuGet advisory dataset.' }
@{ serviceIndex = $NuGetServiceIndex; advisoryPages = $health } |
    ConvertTo-Json -Depth 20 | Set-Content "$output\feed-health.json"

$projects = @(Get-ChildItem src, tests -Filter *.csproj -Recurse -File) +
    @(Get-Item 'packaging\wix\PromptSaver.Installer\PromptSaver.Installer.wixproj')
foreach ($project in $projects) {
    $name = $project.BaseName
    dotnet restore $project.FullName --locked-mode -p:NuGetAudit=true -p:NuGetAuditMode=all -p:NuGetAuditLevel=low `
        '-p:WarningsAsErrors=NU1900%3BNU1905' *> "$output\$name-restore.log"
    if ($LASTEXITCODE -ne 0) { $failures.Add("$name locked restore/audit failed"); continue }
    dotnet list $project.FullName package --vulnerable --include-transitive --format json --source $NuGetServiceIndex *> "$output\$name-audit.json"
    if ($LASTEXITCODE -ne 0) { $failures.Add("$name vulnerability query failed"); continue }
    $audit = Get-Content "$output\$name-audit.json" -Raw | ConvertFrom-Json
    if ($audit.problems -or !$audit.projects) { $failures.Add("$name invalid audit report"); continue }
    foreach ($framework in $audit.projects.frameworks) {
        foreach ($package in @($framework.topLevelPackages) + @($framework.transitivePackages)) {
            foreach ($finding in @($package.vulnerabilities)) {
                if ($finding.severity -in @('High', 'Critical')) {
                    $failures.Add("$name $($package.id): $($finding.advisoryurl)")
                }
            }
        }
    }
    dotnet list $project.FullName package --outdated --include-transitive --format json --source $NuGetServiceIndex *> "$output\$name-updates.json"
    if ($LASTEXITCODE -ne 0) { $failures.Add("$name update discovery failed") }
}

[xml] $installer = Get-Content 'packaging\wix\PromptSaver.Installer\PromptSaver.Installer.wixproj'
if ($installer.Project.Sdk -notmatch '^WixToolset\.Sdk/(\d+\.\d+\.\d+)$') { throw 'WiX SDK must have an explicit version pin.' }
$wixVersion = $Matches[1]
$packageResource = @($index.resources | Where-Object { $_.'@type' -eq 'PackageBaseAddress/3.0.0' })
if ($packageResource.Count -ne 1) { throw 'NuGet version discovery is unavailable.' }
$wixVersions = Invoke-RestMethod "$($packageResource[0].'@id'.TrimEnd('/'))/wixtoolset.sdk/index.json"
if ($wixVersion -notin $wixVersions.versions) { throw 'Pinned WiX is unavailable on the configured feed.' }
$wixVersions | ConvertTo-Json -Depth 10 | Set-Content "$output\wix-available-versions.json"
$globalPackages = dotnet nuget locals global-packages --list --force-english-output
if ($LASTEXITCODE -ne 0 -or $globalPackages -notmatch '^global-packages:\s*(.+)$') { throw 'Cannot locate WiX SDK.' }
$sdkRoot = Join-Path $Matches[1] "wixtoolset.sdk\$wixVersion"
$manifests = @(Get-ChildItem "$sdkRoot\tools" -Filter *.deps.json -File -Recurse)
if (!$manifests.Count) { throw 'WiX tool dependency manifests are missing.' }
$toolPackages = @{ "wixtoolset.sdk/$wixVersion" = @{ id = 'wixtoolset.sdk'; version = $wixVersion } }
foreach ($manifest in $manifests) {
    $deps = Get-Content $manifest.FullName -Raw | ConvertFrom-Json -AsHashtable
    foreach ($target in $deps.targets.Values) {
        foreach ($identity in $target.Keys) {
            $assets = @($target[$identity].runtime.Keys) + @($target[$identity].runtimeTargets.Keys)
            $present = @($assets | Where-Object {
                $_ -and (Test-Path (Join-Path $manifest.DirectoryName ([IO.Path]::GetFileName($_))))
            })
            if ($present.Count) {
                $id, $version = $identity -split '/', 2
                $toolPackages[$identity] = @{ id = $id; version = $version; assets = $present }
            }
        }
    }
}
if ($toolPackages.Count -lt 2) { throw 'WiX physical tool inventory is incomplete.' }
$toolPackages.Values | ConvertTo-Json -Depth 20 | Set-Content "$output\wix-tool-components.json"
$nugetAssembly = Get-ChildItem (Join-Path (Split-Path (Get-Command dotnet).Source) 'sdk') -Filter NuGet.Versioning.dll -Recurse |
    Sort-Object FullName -Descending | Select-Object -First 1
if (!$nugetAssembly) { throw 'NuGet.Versioning is unavailable for SDK advisory matching.' }
Add-Type -Path $nugetAssembly.FullName
foreach ($package in $toolPackages.Values) {
    foreach ($advisories in $advisoryData) {
        foreach ($finding in @($advisories[$package.id.ToLowerInvariant()])) {
            if ($null -eq $finding) { continue }
            if ([NuGet.Versioning.VersionRange]::Parse($finding.versions).Satisfies([NuGet.Versioning.NuGetVersion]::Parse($package.version))) {
                @{ package = $package; advisory = $finding } | ConvertTo-Json -Depth 20 -Compress |
                    Add-Content "$output\wix-advisories.jsonl"
                if ([int]$finding.severity -ge 2) { $failures.Add("WiX tool $($package.id)/$($package.version): $($finding.url)") }
            }
        }
    }
}
if ($failures.Count) { throw ($failures -join "`n") }
