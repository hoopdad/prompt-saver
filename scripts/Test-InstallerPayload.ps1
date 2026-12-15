[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Installer,
    [Parameter(Mandatory)][ValidateSet('win-x64', 'win-arm64')][string] $RuntimeIdentifier,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [string] $ExpectedPublishDirectory,
    [ValidateSet('Observe', 'Unsigned', 'Signed')][string] $SignaturePolicy = 'Observe'
)
$ErrorActionPreference = 'Stop'
$output = [IO.Path]::GetFullPath($OutputDirectory)
New-Item $output -ItemType Directory -Force | Out-Null
$msi = [IO.Path]::GetFullPath($Installer)
$signature = Get-AuthenticodeSignature $msi
@{
    installerSha256 = (Get-FileHash $msi).Hash.ToLowerInvariant()
    signatureStatus = [string]$signature.Status
    signer = $signature.SignerCertificate.Thumbprint
    timestampSigner = $signature.TimeStamperCertificate.Thumbprint
} | ConvertTo-Json | Set-Content "$output\installer.json"
$extract = Join-Path $output 'extracted'
$process = Start-Process msiexec.exe -ArgumentList @('/a', "`"$msi`"", '/qn', "TARGETDIR=`"$extract`"", '/L*v', "`"$output\extract.log`"") -PassThru
if (!$process.WaitForExit(180000)) { $process.Kill(); throw 'Administrative extraction timed out.' }
if ($process.ExitCode -ne 0) { throw "Administrative extraction failed: $($process.ExitCode)" }
$executables = @(Get-ChildItem $extract -Filter PromptSaver.Desktop.exe -File -Recurse)
if ($executables.Count -ne 1) { throw 'Unexpected extracted installer layout.' }
$publish = $executables[0].DirectoryName
$signing = & "$PSScriptRoot\Get-ReleaseSignatureEvidence.ps1" -Installer $msi -Executable $executables[0].FullName -Policy $SignaturePolicy
$signing | ConvertTo-Json | Set-Content "$output\signatures.json"
if ($ExpectedPublishDirectory) {
    $expectedRoot = [IO.Path]::GetFullPath($ExpectedPublishDirectory)
    $expected = @(Get-ChildItem $expectedRoot -File -Recurse)
    $actual = @(Get-ChildItem $publish -File -Recurse)
    if ($expected.Count -ne $actual.Count) { throw 'Installer and publish file counts differ.' }
    foreach ($file in $expected) {
        $relative = [IO.Path]::GetRelativePath($expectedRoot, $file.FullName)
        $extracted = Join-Path $publish $relative
        if (!(Test-Path -LiteralPath $extracted) -or
            (Get-FileHash $file.FullName).Hash -ne (Get-FileHash $extracted).Hash) {
            throw "Installer payload differs from publish: $relative"
        }
    }
}
& "$PSScriptRoot\Test-PayloadSecurity.ps1" -PublishDirectory $publish -RuntimeIdentifier $RuntimeIdentifier -OutputDirectory "$output\scan"
