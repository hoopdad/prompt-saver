[CmdletBinding()]
param(
    [switch] $Register,
    [switch] $Unregister,
    [string] $InstallDirectory = "$env:LOCALAPPDATA\Programs\Prompt Saver",
    [string] $WorkDirectory = "$env:LOCALAPPDATA\Programs\Prompt Saver Updater"
)
# Installs the latest published release over an older one for the current user, without elevation. Runs in Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$taskName = 'Prompt Saver Updater'

if ($Register -or $Unregister) {
    if ($Unregister) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Remove-Item -LiteralPath $WorkDirectory -Recurse -Force
        return
    }
    $null = New-Item -ItemType Directory -Force -Path $WorkDirectory
    $script = Join-Path $WorkDirectory 'Update-PromptSaver.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $script -Force
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
    $trigger = New-ScheduledTaskTrigger -Daily -At '09:00'
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    $null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Description 'Installs the latest published Prompt Saver release.' -Force
    return
}

function Write-Result([string] $Message) {
    "$([DateTime]::UtcNow.ToString('s'))Z $Message" | Add-Content -LiteralPath (Join-Path $WorkDirectory 'update.log')
    Write-Output $Message
}

function Show-Failure([string] $Message) {
    try {
        $manager = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $toast = $manager::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
        $text = $toast.GetElementsByTagName('text')
        $null = $text.Item(0).AppendChild($toast.CreateTextNode('Prompt Saver could not update'))
        $null = $text.Item(1).AppendChild($toast.CreateTextNode("$Message Details: $(Join-Path $WorkDirectory 'update.log')"))
        # Windows shows notifications only from a registered application, so this uses Windows PowerShell's identity.
        $manager::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe').Show([Windows.UI.Notifications.ToastNotification]::new($toast))
    } catch {
        Write-Warning "Could not show a notification: $($_.Exception.Message)"
    }
}

$msi = $version = $null
$sums = Join-Path $WorkDirectory 'SHA256SUMS.txt'
try {
    # Windows lists per-user packages under HKLM too, so read the version that only a per-user package writes here.
    $getInstalled = {
        Get-ItemProperty 'HKCU:\Software\PromptSaver\Installer' -ErrorAction SilentlyContinue |
            Where-Object Version | ForEach-Object { [version]$_.Version }
    }
    $installed = & $getInstalled
    if (!$installed) { Write-Result 'Prompt Saver is not installed for this user.'; return }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Withdrawn releases are drafts, which this address never serves. The GitHub API is avoided because its
    # anonymous hourly limit is shared by everyone on the same network.
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/hoopdad/prompt-saver/releases/latest/download/SHA256SUMS.txt' -OutFile $sums
    $checksums = @{}
    foreach ($line in Get-Content -LiteralPath $sums) {
        if ($line -cmatch '^([0-9a-f]{64})  (PromptSaver-(\d+\.\d+\.\d+)-win-(?:x64|arm64)\.msi)$') { $checksums[$Matches[2]] = $Matches[1]; $version = $Matches[3] }
    }
    if (!$version) { throw 'The latest release lists no installers.' }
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
    $expected = $checksums[$name]
    if (!$expected) { throw "The latest release has no checksum for $name." }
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
    Show-Failure $_.Exception.Message
    throw
} finally {
    foreach ($file in $msi, $sums) { if ($file -and (Test-Path -LiteralPath $file)) { Remove-Item -LiteralPath $file -Force } }
}
