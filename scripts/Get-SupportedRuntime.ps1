[CmdletBinding()]
param([string] $OutputDirectory = 'artifacts\security\runtime')

$ErrorActionPreference = 'Stop'
New-Item $OutputDirectory -ItemType Directory -Force | Out-Null
$response = Invoke-WebRequest 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json'
$response.Content | Set-Content "$OutputDirectory\dotnet-releases.json"
$metadata = $response.Content | ConvertFrom-Json
if ($metadata.'support-phase' -notin @('active', 'maintenance') -or
    [datetime]$metadata.'eol-date' -le [datetime]::UtcNow -or
    $metadata.'latest-runtime' -notmatch '^10\.0\.\d+$') {
    throw 'Missing or unsupported .NET 10 servicing metadata.'
}
@{
    url = $response.BaseResponse.RequestMessage.RequestUri.AbsoluteUri
    retrievedUtc = [datetime]::UtcNow.ToString('o')
    httpDate = $response.Headers.Date
    etag = $response.Headers.ETag
    latestRuntime = $metadata.'latest-runtime'
    supportPhase = $metadata.'support-phase'
    endOfSupport = $metadata.'eol-date'
} | ConvertTo-Json -Depth 10 | Set-Content "$OutputDirectory\feed-health.json"
if ($env:GITHUB_OUTPUT) { "version=$($metadata.'latest-runtime')" | Add-Content $env:GITHUB_OUTPUT }
$metadata.'latest-runtime'
