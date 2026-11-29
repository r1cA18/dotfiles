#Requires -RunAsAdministrator
# Bring Windows on rwc to the state this directory declares.
# Run from an elevated PowerShell signed in as r1ca18. Every step can run again;
# rerun after editing configuration.dsc.yaml, wslconfig or terminal-fragment.json.
$ErrorActionPreference = 'Stop'
$distro = 'Ubuntu-26.04'
$githubKeys = 'https://github.com/r1cA18.keys'

function Step([string]$message) { Write-Host "setup: $message" }

Step 'OpenSSH server'
$capability = Get-WindowsCapability -Online -Name 'OpenSSH.Server*'
if ($capability.State -ne 'Installed') {
    Add-WindowsCapability -Online -Name $capability.Name | Out-Null
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
}
New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -PropertyType String -Force `
    -Value "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" | Out-Null

Step 'SSH keys from GitHub'
# r1ca18 is an administrator, so sshd reads this file and ignores ~/.ssh/authorized_keys.
# sshd also ignores the file unless only Administrators and SYSTEM can access it.
$keysFile = "$env:ProgramData\ssh\administrators_authorized_keys"
$keys = (Invoke-RestMethod -Uri $githubKeys).Trim()
if (-not $keys) { throw "no keys at $githubKeys" }
Set-Content -Path $keysFile -Value $keys -Encoding ascii
icacls.exe $keysFile /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null

Step 'apps and settings (winget configure)'
winget configure --file "$PSScriptRoot\configuration.dsc.yaml" `
    --accept-configuration-agreements --disable-interactivity
if ($LASTEXITCODE -ne 0) { throw "winget configure failed with exit code $LASTEXITCODE" }

Step 'WSL and Windows Terminal settings'
Copy-Item -Path "$PSScriptRoot\wslconfig" -Destination "$env:USERPROFILE\.wslconfig" -Force
$fragments = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\dotfiles"
New-Item -ItemType Directory -Force -Path $fragments | Out-Null
Copy-Item -Path "$PSScriptRoot\terminal-fragment.json" -Destination "$fragments\dotfiles.json" -Force

Step "WSL distro $distro"
$env:WSL_UTF8 = '1'
$installed = @(wsl.exe --list --quiet 2>$null | ForEach-Object { $_.Trim() })
if ($installed -notcontains $distro) {
    Write-Host "setup: create the Linux user r1ca18 when asked, then type exit to continue"
    wsl.exe --install --distribution $distro
    if ($LASTEXITCODE -ne 0) { throw "wsl --install failed; restart Windows and run setup.ps1 again" }
}

Step 'keep WSL running while signed in'
# WSL stops an idle distro, which would take sshd and tailscaled down with it.
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
    -Argument "--headless $env:SystemRoot\System32\wsl.exe --distribution $distro --exec sleep infinity"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries
Register-ScheduledTask -TaskName 'WSL keep-alive' -Action $action -Trigger $trigger `
    -Settings $settings -Force | Out-Null

Step 'done; continue inside WSL with docs/guides/windows.md'
