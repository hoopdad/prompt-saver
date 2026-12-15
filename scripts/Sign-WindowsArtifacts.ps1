[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Path,

    [Parameter(Mandatory)]
    [string] $CertificatePath,

    [Parameter(Mandatory)]
    [string] $CertificatePassword,

    [string] $TimestampUrl = "http://timestamp.digicert.com"
)

$ErrorActionPreference = "Stop"
$signTool = Get-Command signtool.exe -ErrorAction SilentlyContinue
if (!$signTool) {
    $signToolPath = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -File |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (!$signToolPath) { throw 'Windows SDK signtool.exe is required.' }
    $signTool = Get-Command $signToolPath.FullName -ErrorAction Stop
}
$files = @(
    Get-ChildItem -LiteralPath $Path -File -Recurse |
        Where-Object {
            $_.Extension -eq '.msi' -or
            ($_.Name -like 'PromptSaver.*' -and $_.Extension -in @('.exe', '.dll'))
        } |
        Sort-Object FullName
)
if (!$files.Count) { throw "No signable artifacts found under $Path." }

foreach ($file in $files) {
    & $signTool.Source sign /fd SHA256 /td SHA256 /tr $TimestampUrl /f $CertificatePath /p $CertificatePassword $file.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "Authenticode signing failed for $($file.FullName)."
    }

    & $signTool.Source verify /pa /all $file.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "Authenticode verification failed for $($file.FullName)."
    }
    $signature = Get-AuthenticodeSignature $file.FullName
    if ($signature.Status -ne 'Valid' -or !$signature.TimeStamperCertificate) {
        throw "Trusted timestamped signature required: $($file.FullName)"
    }
}
