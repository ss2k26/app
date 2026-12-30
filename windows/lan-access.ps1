# Opens the dev sites (https://*.mysite.test) to phones / other PCs on the same Wi-Fi or LAN.
#
# Problem: with the Docker engine inside WSL2 (NAT mode), ports 80/443 are only forwarded to this PC's localhost,
#          and Windows Firewall blocks the rest -> "connection timeout" from a phone.
# Fix:     netsh portproxy  <LAN IP>:80/443 -> 127.0.0.1, plus a firewall rule limited to the local subnet.
#          Docker Desktop already listens on every address: then only the firewall rule is added.
#
# The settings survive reboots. Run "start" again when the PC gets another IP.
#   lan-access.ps1                        start (default), IP = adapter with the default gateway
#   lan-access.ps1 -Ip 192.168.1.13       use this IP
#   lan-access.ps1 -Action stop|status
param(
    [ValidateSet('start', 'stop', 'status')][string]$Action = 'start',
    [string]$Ip = ''
)
$ErrorActionPreference = 'Stop'
$ruleName = 'platform LAN access'
$oldRules = @('Dev web LAN')        # name used when this was set up by hand
$ports    = @(80, 443)

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {            # netsh portproxy and firewall rules need Administrator
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Action', $Action)
    if ($Ip) { $a += @('-Ip', $Ip) }
    Start-Process powershell -Verb RunAs -ArgumentList $a
    exit
}

function Get-LanIp {
    $c = @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' })
    $hw = @($c | Where-Object { $_.NetAdapter.HardwareInterface })     # prefer Wi-Fi / Ethernet over VPN adapters
    if ($hw.Count) { $c = $hw }
    if (-not $c.Count) { return $null }
    return @($c[0].IPv4Address)[0].IPAddress
}

# removes only forwards of ports 80/443 to localhost (the WSL MySQL bridge and your own entries stay)
function Remove-Forwards {
    foreach ($type in 'v4tov4', 'v4tov6') {
        foreach ($l in (& netsh.exe interface portproxy show $type)) {
            if ($l -match '^\s*(\S+)\s+(80|443)\s+(127\.0\.0\.1|::1)\s+(80|443)\s*$') {
                & netsh.exe interface portproxy delete $type "listenaddress=$($Matches[1])" "listenport=$($Matches[2])" | Out-Null
            }
        }
    }
}
function Remove-Rules {
    foreach ($n in (@($ruleName) + $oldRules)) {
        Get-NetFirewallRule -DisplayName $n -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    }
}
function Get-Listeners([int]$port) {
    return @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
}

function Start-Access {
    if (-not $script:Ip) { $script:Ip = Get-LanIp }
    if (-not $script:Ip) { throw 'No LAN IP found. Connect to Wi-Fi / LAN, or pass it: lan-access.ps1 -Ip 192.168.1.13' }
    Set-Service iphlpsvc -StartupType Automatic      # "IP Helper" runs the portproxy
    Start-Service iphlpsvc
    Remove-Forwards
    Start-Sleep -Seconds 1
    foreach ($p in $ports) {
        $listen = Get-Listeners $p
        $public = @($listen | Where-Object { $_.LocalAddress -eq '0.0.0.0' -or $_.LocalAddress -eq $script:Ip })
        if ($public.Count) {
            $name = (Get-Process -Id $public[0].OwningProcess -ErrorAction SilentlyContinue).ProcessName
            if ($name -like 'com.docker*') { Write-Host "Port ${p}: Docker Desktop already listens on all addresses, no forward needed." }
            else { Write-Host "Port ${p}: already used by '$name' on Windows (IIS?). Stop it, then run this again." -ForegroundColor Yellow }
            continue
        }
        $type = 'v4tov4'; $target = '127.0.0.1'
        $v4 = @($listen | Where-Object { $_.LocalAddress -eq '127.0.0.1' })
        $v6 = @($listen | Where-Object { $_.LocalAddress -eq '::1' -or $_.LocalAddress -eq '::' })
        if (-not $v4.Count -and $v6.Count) { $type = 'v4tov6'; $target = '::1' }
        if (-not $listen.Count) { Write-Host "Port ${p}: nothing listens yet - start the proxy in WSL: bin/platform up traefik" -ForegroundColor Yellow }
        & netsh.exe interface portproxy add $type "listenaddress=$($script:Ip)" "listenport=$p" "connectaddress=$target" "connectport=$p" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "netsh could not forward port $p" }
        Write-Host "Forward: $($script:Ip):$p -> ${target}:$p" -ForegroundColor Green
    }
    Remove-Rules
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $ports `
        -RemoteAddress LocalSubnet -Profile Any | Out-Null
    Write-Host "Firewall: ports 80/443 open for the local subnet only." -ForegroundColor Green

    $ok = (Test-NetConnection -ComputerName $script:Ip -Port 443 -WarningAction SilentlyContinue).TcpTestSucceeded
    if ($ok) { Write-Host "`nTest OK: $($script:Ip):443 answers." -ForegroundColor Green }
    else { Write-Host "`nTest FAILED: $($script:Ip):443 does not answer. Is traefik running?" -ForegroundColor Red }
    $ca = Join-Path (Split-Path -Parent $PSScriptRoot) 'certs\rootCA.crt'
    Write-Host "`nOn the phone:" -ForegroundColor Cyan
    Write-Host "  1. DNS: point *.mysite.test names to $($script:Ip)"
    Write-Host "  2. Trust the certificate (once): copy $ca to the phone, install it as a CA certificate"
}

try {
    switch ($Action) {
        'start' { Start-Access }
        'stop' {
            Remove-Forwards
            Remove-Rules
            Write-Host 'LAN access closed. (Docker Desktop: its ports may stay reachable if another firewall rule allows Docker.)' -ForegroundColor Green
        }
        'status' {
            Write-Host "LAN IP: $(Get-LanIp)"
            & netsh.exe interface portproxy show all
            if (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue) { Write-Host "Firewall rule '$ruleName': present" }
            else { Write-Host "Firewall rule '$ruleName': not present" }
        }
    }
} catch {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
}
pause
