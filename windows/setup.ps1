#Requires -RunAsAdministrator
# Bring Windows on rwc to the state this directory declares.
# Run from an elevated PowerShell signed in as r1ca18. Every step can run again;
# rerun after editing configuration.dsc.yaml.
$ErrorActionPreference = 'Stop'
$githubKeys = 'https://github.com/r1cA18.keys'

function Step([string]$message) { Write-Host "setup: $message" }

function Enable-OpenSSHServer {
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
}

function Sync-AuthorizedKeys {
    Step 'SSH keys from GitHub (+ optional local keys)'
    # r1ca18 is an administrator, so sshd reads this file and ignores ~/.ssh/authorized_keys.
    # sshd also ignores the file unless only Administrators and SYSTEM can access it.
    # Put host-local extra keys (e.g. Home Assistant shutdown key) in
    # C:\ProgramData\ssh\administrators_authorized_keys.local so reruns preserve them.
    $keysFile = "$env:ProgramData\ssh\administrators_authorized_keys"
    $localKeysFile = "$env:ProgramData\ssh\administrators_authorized_keys.local"
    $keys = @((Invoke-RestMethod -Uri $githubKeys).Trim())
    if (Test-Path -LiteralPath $localKeysFile) {
        $localKeys = (Get-Content -LiteralPath $localKeysFile -Raw).Trim()
        if ($localKeys) { $keys += $localKeys }
    }
    $combinedKeys = ($keys | Where-Object { $_ }) -join "`n"
    if (-not $combinedKeys) { throw "no keys at $githubKeys" }
    Set-Content -Path $keysFile -Value $combinedKeys -Encoding ascii
    icacls.exe $keysFile /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
}

function Invoke-WinGetConfiguration {
    Step 'apps and settings (winget configure)'
    winget configure --file "$PSScriptRoot\configuration.dsc.yaml" `
        --accept-configuration-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) { throw "winget configure failed with exit code $LASTEXITCODE" }
}

function Enable-TailscaleUnattended {
    Step 'Tailscale unattended mode (connect before Windows sign-in)'
    $tailscaleCmd = Get-Command tailscale -ErrorAction SilentlyContinue
    if (-not $tailscaleCmd -and (Test-Path 'C:\Program Files\Tailscale\tailscale.exe')) {
        $tailscaleCmd = Get-Command 'C:\Program Files\Tailscale\tailscale.exe'
    }
    if (-not $tailscaleCmd) {
        Step 'Tailscale not installed; skipping unattended mode'
        return
    }
    $tsStatus = & $tailscaleCmd.Source status --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
    if (-not $tsStatus -or $tsStatus.BackendState -ne 'Running') {
        Step 'Tailscale not signed in yet; skipping unattended mode'
        return
    }
    & $tailscaleCmd.Source set --unattended
    if ($LASTEXITCODE -ne 0) { throw "tailscale set --unattended failed with exit code $LASTEXITCODE" }
}

function Enable-WiredWakeOnLan {
    Step 'Wake-on-LAN (wired Ethernet)'
    $wiredAdapters = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
        Where-Object { $_.MediaType -eq '802.3' -and $_.Status -eq 'Up' })
    if ($wiredAdapters.Count -eq 0) {
        Step 'no active wired Ethernet adapter found; skipping WOL'
        return
    }
    $advDesired = @{
        '*WakeOnMagicPacket' = '1'
        'EnablePME'          = '1'
        '*WakeOnPattern'     = '0'
        'WakeOnLink'         = '0'
    }
    foreach ($nic in $wiredAdapters) {
        Set-NetAdapterPowerManagement -Name $nic.Name `
            -WakeOnMagicPacket Enabled -WakeOnPattern Disabled -ErrorAction SilentlyContinue
        foreach ($kw in $advDesired.Keys) {
            $prop = Get-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -ErrorAction SilentlyContinue
            if ($prop -and ($prop.RegistryValue -join ',') -ne $advDesired[$kw]) {
                Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -RegistryValue $advDesired[$kw]
            }
        }
        & powercfg /deviceenablewake $nic.InterfaceDescription | Out-Null
        $pnpMatch = [regex]::Escape($nic.PnPDeviceID)
        $magicOnly = Get-CimInstance -Namespace root\wmi -ClassName MSNdis_DeviceWakeOnMagicPacketOnly -ErrorAction SilentlyContinue |
            Where-Object { $_.InstanceName -match $pnpMatch }
        foreach ($inst in $magicOnly) {
            if (-not $inst.EnableWakeOnMagicPacketOnly) {
                Set-CimInstance -InputObject $inst -Property @{ EnableWakeOnMagicPacketOnly = $true }
            }
        }
    }
}

function Configure-Sunshine {
    Step 'Sunshine service and base config'
    $sunshineService = Get-Service -Name 'SunshineService' -ErrorAction SilentlyContinue
    if (-not $sunshineService) {
        Step 'SunshineService not found; skipping Sunshine config'
        return
    }
    Set-Service -Name 'SunshineService' -StartupType Automatic
    $sunshineDir = Join-Path $env:ProgramFiles 'Sunshine\config'
    $sunshineConf = Join-Path $sunshineDir 'sunshine.conf'
    if (-not (Test-Path -LiteralPath $sunshineDir)) {
        New-Item -ItemType Directory -Path $sunshineDir -Force | Out-Null
    }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    if (Test-Path -LiteralPath $sunshineConf) {
        foreach ($line in [System.IO.File]::ReadAllLines($sunshineConf)) {
            [void]$lines.Add($line)
        }
    }
    $desired = [ordered]@{
        'encoder'               = 'nvenc'
        'upnp'                  = 'disabled'
        'origin_web_ui_allowed' = 'lan'
    }
    $changed = $false
    foreach ($key in $desired.Keys) {
        $targetLine = "$key = $($desired[$key])"
        $pattern = "^\s*$([regex]::Escape($key))\s*="
        $matchedIndex = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match $pattern) {
                $matchedIndex = $i
                break
            }
        }
        if ($matchedIndex -ge 0) {
            if ($lines[$matchedIndex].Trim() -ne $targetLine) {
                $lines[$matchedIndex] = $targetLine
                $changed = $true
            }
        } else {
            [void]$lines.Add($targetLine)
            $changed = $true
        }
    }
    if ($changed -or -not (Test-Path -LiteralPath $sunshineConf)) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($sunshineConf, (($lines.ToArray() -join "`n") + "`n"), $utf8NoBom)
        Restart-Service -Name 'SunshineService' -Force
    } elseif ($sunshineService.Status -ne 'Running') {
        Start-Service -Name 'SunshineService'
    }
}

Enable-OpenSSHServer
Sync-AuthorizedKeys
Invoke-WinGetConfiguration
Enable-TailscaleUnattended
Enable-WiredWakeOnLan
Configure-Sunshine
Step 'done'
