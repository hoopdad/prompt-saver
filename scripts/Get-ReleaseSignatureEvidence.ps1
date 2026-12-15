[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Installer,
    [Parameter(Mandatory)][string] $Executable,
    [ValidateSet('Observe', 'Unsigned', 'Signed')][string] $Policy = 'Observe'
)
$ErrorActionPreference = 'Stop'
$msi = Get-AuthenticodeSignature $Installer
$exe = Get-AuthenticodeSignature $Executable
if ($Policy -eq 'Signed' -and (
    $msi.Status -ne 'Valid' -or $exe.Status -ne 'Valid' -or
    !$msi.TimeStamperCertificate -or !$exe.TimeStamperCertificate -or
    !$msi.SignerCertificate -or
    $exe.SignerCertificate.Thumbprint -ne $msi.SignerCertificate.Thumbprint)) {
    throw 'Requested signed mode requires matching trusted, timestamped final MSI and application signatures.'
}
if ($Policy -eq 'Unsigned' -and ($msi.Status -ne 'NotSigned' -or $exe.Status -ne 'NotSigned')) {
    throw 'Requested unsigned mode requires explicitly unsigned final MSI and application bytes.'
}
@{
    policy = $Policy
    installerStatus = [string]$msi.Status
    executableStatus = [string]$exe.Status
    signer = $msi.SignerCertificate.Thumbprint
    timestampSigner = $msi.TimeStamperCertificate.Thumbprint
}
