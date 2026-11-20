<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 2 (partie B) : verification de l'annuaire, zone inverse et redirecteurs DNS.

.DESCRIPTION
    A executer sur DC01 APRES le redemarrage de 02a, connecte en ASRCORP\Administrator,
    dans PowerShell "en tant qu'administrateur". Attendre ~5 minutes apres l'ouverture de session
    (le temps que SYSVOL et les enregistrements DNS se mettent en place).
      1. verifie les services NTDS, DNS, Netlogon, KDC et les partages SYSVOL / NETLOGON
      2. cree la zone de recherche inversee 20.168.192.in-addr.arpa integree a AD + le PTR de DC01
      3. configure les redirecteurs 8.8.8.8 et 1.1.1.1
      4. teste la resolution directe, inverse et SRV (_ldap)
      5. lance dcdiag /v et enregistre le resultat
    Journaux : C:\Logs\02b_verification_DNS.log et C:\Logs\dcdiag_phase2.txt
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$Domaine     = 'asrcorp.local'
$Reseau      = '192.168.20.0/24'
$ZoneInverse = '20.168.192.in-addr.arpa'
$Redirecteurs = '8.8.8.8', '1.1.1.1'

Start-Transcript -Path C:\Logs\02b_verification_DNS.log -Append

function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red }
}

# ---------------- 1. Services et partages ----------------
Write-Host "`n=== Services de l'annuaire ===" -ForegroundColor Cyan
foreach ($s in 'NTDS', 'DNS', 'Netlogon', 'Kdc') {
    $svc = Get-Service $s
    Test-Etape "Service $s ($($svc.DisplayName)) : $($svc.Status)" { $svc.Status -eq 'Running' }
}
Write-Host "`n=== Partages SYSVOL et NETLOGON ===" -ForegroundColor Cyan
foreach ($p in 'SYSVOL', 'NETLOGON') {
    Test-Etape "Partage $p" { [bool](Get-SmbShare -Name $p -ErrorAction SilentlyContinue) }
}
Get-SmbShare -Name SYSVOL, NETLOGON -ErrorAction SilentlyContinue | Format-Table Name, Path -AutoSize

# ---------------- 2. Zone inverse + PTR ----------------
Write-Host "`n=== Zone de recherche inversee ===" -ForegroundColor Cyan
if (-not (Get-DnsServerZone -Name $ZoneInverse -ErrorAction SilentlyContinue)) {
    Add-DnsServerPrimaryZone -NetworkId $Reseau -ReplicationScope Forest -DynamicUpdate Secure
    Write-Host "Zone $ZoneInverse creee (integree AD, replication foret, mises a jour securisees)"
}
if (-not (Get-DnsServerResourceRecord -ZoneName $ZoneInverse -Name '10' -RRType Ptr -ErrorAction SilentlyContinue)) {
    Add-DnsServerResourceRecordPtr -ZoneName $ZoneInverse -Name '10' -PtrDomainName "DC01.$Domaine"
    Write-Host "Enregistrement PTR 192.168.20.10 -> DC01.$Domaine ajoute"
}
Get-DnsServerZone | Format-Table ZoneName, ZoneType, IsDsIntegrated, IsReverseLookupZone -AutoSize

# ---------------- 3. Redirecteurs ----------------
Write-Host "=== Redirecteurs DNS ===" -ForegroundColor Cyan
Set-DnsServerForwarder -IPAddress $Redirecteurs
(Get-DnsServerForwarder).IPAddress | ForEach-Object { Write-Host "Redirecteur : $_" }

# ---------------- 4. Tests de resolution ----------------
Write-Host "`n=== Tests de resolution DNS ===" -ForegroundColor Cyan
Test-Etape "Directe : DC01.$Domaine -> 192.168.20.10" {
    (Resolve-DnsName "DC01.$Domaine" -Type A -Server 127.0.0.1).IPAddress -contains '192.168.20.10' }
Test-Etape "Inverse : 192.168.20.10 -> DC01.$Domaine" {
    (Resolve-DnsName '192.168.20.10' -Server 127.0.0.1).NameHost -eq "DC01.$Domaine" }
Test-Etape "SRV : _ldap._tcp.dc._msdcs.$Domaine" {
    [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domaine" -Type SRV -Server 127.0.0.1) }
Test-Etape "SRV : _kerberos._tcp.$Domaine" {
    [bool](Resolve-DnsName "_kerberos._tcp.$Domaine" -Type SRV -Server 127.0.0.1) }
Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domaine" -Type SRV -Server 127.0.0.1 |
    Format-Table Name, NameTarget, Port -AutoSize

# ---------------- 5. dcdiag ----------------
Write-Host "=== dcdiag /v (resultat complet dans C:\Logs\dcdiag_phase2.txt) ===" -ForegroundColor Cyan
dcdiag /v | Out-File C:\Logs\dcdiag_phase2.txt -Encoding utf8
Select-String -Path C:\Logs\dcdiag_phase2.txt -Pattern 'passed test|failed test' |
    ForEach-Object { $_.Line.Trim() }

Stop-Transcript
Write-Host "`nSi tout est [OK] et aucun 'failed test' important : prendre l'instantane 'AD_DNS_Operationnel'." -ForegroundColor Yellow
