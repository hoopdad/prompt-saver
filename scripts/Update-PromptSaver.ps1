[CmdletBinding()]
param(
    [switch] $Register,
    [switch] $Unregister,
    [string] $InstallDirectory = "$env:ProgramFiles\Prompt Saver",
    # Must stay writable by administrators only: the scheduled task runs this folder's script as SYSTEM.
    [string] $WorkDirectory = "$env:ProgramFiles\Prompt Saver Updater"
)
# Installs the latest published release over an older one. Runs in Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$taskName = 'Prompt Saver Updater'

if ($Register -or $Unregister) {
    $identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (!$identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this from an elevated PowerShell session.' }
    if ($Unregister) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Remove-Item -LiteralPath $WorkDirectory -Recurse -Force
        return
    }
    $null = New-Item -ItemType Directory -Force -Path $WorkDirectory
    $script = Join-Path $WorkDirectory 'Update-PromptSaver.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $script -Force
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
    $triggers = @((New-ScheduledTaskTrigger -Daily -At '09:00'), (New-ScheduledTaskTrigger -AtStartup))
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Description 'Installs the latest published Prompt Saver release.' -Force
    return
}

function Write-Result([string] $Message) {
    "$([DateTime]::UtcNow.ToString('s'))Z $Message" | Add-Content -LiteralPath (Join-Path $WorkDirectory 'update.log')
    Write-Output $Message
}

$msi = $null
try {
    $getInstalled = {
        Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -eq 'Prompt Saver' -and $_.Publisher -eq 'Prompt Saver Contributors' } |
            ForEach-Object { [version]$_.DisplayVersion } | Sort-Object | Select-Object -Last 1
    }
    $installed = & $getInstalled
    if (!$installed) { Write-Result 'Prompt Saver is not installed.'; return }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Withdrawn releases are drafts, which this endpoint never returns.
    $release = Invoke-RestMethod -UseBasicParsing -Uri 'https://api.github.com/repos/hoopdad/prompt-saver/releases/latest' -Headers @{ 'User-Agent' = 'PromptSaverUpdater' }
    if ($release.tag_name -notmatch '^v(\d+\.\d+\.\d+)$') { throw 'The latest release has an unexpected version.' }
    $version = $Matches[1]
    if ([version]$version -le $installed) { Write-Result "Up to date: $installed."; return }

    # An installer for another architecture refuses to upgrade, so match the installed program.
    $exe = [IO.File]::ReadAllBytes((Join-Path $InstallDirectory 'PromptSaver.Desktop.exe'))
    $architecture = switch ([BitConverter]::ToUInt16($exe, [BitConverter]::ToInt32($exe, 0x3C) + 4)) {
        0x8664 { 'x64' }
        0xAA64 { 'arm64' }
        default { throw 'The installed program has an unknown architecture.' }
    }
    if (Get-Process -Name 'PromptSaver.Desktop' -ErrorAction SilentlyContinue) { Write-Result "Waiting to install ${version}: Prompt Saver is open."; return }

    $name = "PromptSaver-$version-win-$architecture.msi"
    $asset = @($release.assets | Where-Object { $_.name -ceq $name })
    if ($asset.Count -ne 1 -or $asset[0].digest -notmatch '^sha256:([0-9a-f]{64})$') { throw "The release has no verifiable $name." }
    $expected = $Matches[1]
    $msi = Join-Path $WorkDirectory $name
    Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/hoopdad/prompt-saver/releases/download/v$version/$name" -OutFile $msi
    if ((Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash -ne $expected) { throw "$name does not match its published checksum." }

    $log = Join-Path $WorkDirectory 'install.log'
    $process = Start-Process "$env:SystemRoot\System32\msiexec.exe" -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/L*v', "`"$log`"") -PassThru -Wait
    if ($process.ExitCode -notin 0, 3010) { throw "Installing $version failed with Windows Installer code $($process.ExitCode)." }
    if ((& $getInstalled) -ne [version]$version) { throw "Windows does not report $version as installed." }
    Write-Result "Updated $installed to $version."
} catch {
    Write-Result "Failed: $($_.Exception.Message)"
    throw
} finally {
    if ($msi -and (Test-Path -LiteralPath $msi)) { Remove-Item -LiteralPath $msi -Force }
}
