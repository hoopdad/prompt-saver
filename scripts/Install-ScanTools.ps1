[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('syft', 'grype')][string[]] $Name,
    [Parameter(Mandatory)][string] $OutputDirectory
)
$ErrorActionPreference = 'Stop'
$output = [IO.Path]::GetFullPath($OutputDirectory)
$tools = Join-Path $output 'tools'
New-Item $tools -ItemType Directory -Force | Out-Null
$pins = @{
    syft = @{ version = '1.57.2'; sha256 = '0a10e03ffd124c304fd7e7491262dba2e5f68eb12378b106d7525146675b2e3a' }
    grype = @{ version = '0.122.1'; sha256 = '24e19d6378782d2da343b80c632e342bcdd3bd1bf44e415a0ff81cf85ce1043a' }
}
foreach ($tool in $Name) {
    $pin = $pins[$tool]
    $archive = Join-Path $tools "$tool.zip"
    Invoke-WebRequest "https://github.com/anchore/$tool/releases/download/v$($pin.version)/${tool}_$($pin.version)_windows_amd64.zip" -OutFile $archive
    if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne $pin.sha256) { throw "$tool checksum mismatch." }
    Expand-Archive $archive (Join-Path $tools $tool) -Force
    $upstream = gh api "repos/anchore/$tool/releases/latest"
    if ($LASTEXITCODE -ne 0) { throw "Cannot discover $tool updates." }
    $upstream | Set-Content "$output\$tool-upstream.json"
    $path = Join-Path $tools "$tool\$tool.exe"
    if ($tool -eq 'grype') {
        $env:GRYPE_DB_VALIDATE_AGE = 'true'
        $env:GRYPE_DB_MAX_ALLOWED_BUILT_AGE = '120h'
        $env:GRYPE_CHECK_FOR_APP_UPDATE = 'false'
        & $path db update *> "$output\grype-db-update.log"
        if ($LASTEXITCODE -ne 0) { throw 'Grype advisory database update failed.' }
        & $path db status -o json *> "$output\grype-db-status.json"
        if ($LASTEXITCODE -ne 0) { throw 'Grype advisory database health check failed.' }
    }
    [pscustomobject]@{ name = $tool; version = $pin.version; sha256 = $pin.sha256; path = $path }
}
