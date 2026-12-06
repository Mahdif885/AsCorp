<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 6 (partie C) : finalisation et verification de DC02 (DNS, DHCP, replication, FSMO).

.DESCRIPTION
    A executer sur DC02 APRES le redemarrage de 09_promotion_DC02.ps1, connecte en ASRCORP\Administrator,
    dans PowerShell "en tant qu'administrateur". DC01 doit etre demarre. Attendre ~5 minutes apres
    l'ouverture de session (premiere replication de SYSVOL).
      1. verifie les services NTDS, DNS, Netlogon, KDC et les partages SYSVOL / NETLOGON de DC02
      2. regle le DNS client des deux controleurs : chacun s'interroge lui-meme, puis l'autre
      3. configure les redirecteurs DNS de DC02 (8.8.8.8, 1.1.1.1) et le PTR 192.168.20.11
      4. ajoute DC02 a l'option DHCP 006 sur DC01 (les postes connaissent ainsi les deux DNS)
      5. prouve la replication multimaitre : un compte cree sur DC02 apparait sur DC01, puis est supprime
      6. affiche repadmin /replsummary, les controleurs, les roles FSMO et lance dcdiag
    Les actions sur DC01 passent par PowerShell a distance (Invoke-Command), active par defaut sur Windows Server.
    Le script peut etre relance sans risque.
    Journaux : C:\Logs\10_verification_DC02.log et C:\Logs\dcdiag_DC02.txt
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, DnsServer
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC02') { throw "Ce script doit etre lance sur DC02 (machine actuelle : $env:COMPUTERNAME)." }

$Domaine      = 'asrcorp.local'
$IPDC01       = '192.168.20.10'
$IPDC02       = '192.168.20.11'
$ZoneInverse  = '20.168.192.in-addr.arpa'
$Redirecteurs = '8.8.8.8', '1.1.1.1'
$ScopeId      = '192.168.20.0'
$CompteTest   = 'test.replication'

Start-Transcript -Path C:\Logs\10_verification_DC02.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# ---------------- 1. Services et partages ----------------
Write-Host "`n=== 1. Services et partages de DC02 ===" -ForegroundColor Cyan
foreach ($s in 'NTDS', 'DNS', 'Netlogon', 'Kdc', 'DFSR') {
    Test-Etape "Service $s : $((Get-Service $s).Status)" { (Get-Service $s).Status -eq 'Running' }
}
foreach ($p in 'SYSVOL', 'NETLOGON') {
    Test-Etape "Partage $p sur DC02" { [bool](Get-SmbShare -Name $p -ErrorAction SilentlyContinue) }
}

# ---------------- 2. DNS client des deux controleurs ----------------
Write-Host "`n=== 2. DNS client : soi-meme d'abord, l'autre controleur ensuite ===" -ForegroundColor Cyan
$carte = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
Set-DnsClientServerAddress -InterfaceIndex $carte.ifIndex -ServerAddresses $IPDC02, $IPDC01
Write-Host "DC02 : DNS $IPDC02, $IPDC01"
Invoke-Command -ComputerName "DC01.$Domaine" -ArgumentList $IPDC01, $IPDC02 -ScriptBlock {
    param($a, $b)
    $c = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    Set-DnsClientServerAddress -InterfaceIndex $c.ifIndex -ServerAddresses $a, $b
}
Write-Host "DC01 : DNS $IPDC01, $IPDC02"
ipconfig /registerdns | Out-Null

# ---------------- 3. Redirecteurs + PTR ----------------
Write-Host "`n=== 3. Redirecteurs et enregistrement inverse de DC02 ===" -ForegroundColor Cyan
Set-DnsServerForwarder -IPAddress $Redirecteurs     # les redirecteurs sont propres a chaque serveur : non repliques
Write-Host "Redirecteurs de DC02 : $((Get-DnsServerForwarder).IPAddress -join ', ')"
if (-not (Get-DnsServerResourceRecord -ZoneName $ZoneInverse -Name '11' -RRType Ptr -ErrorAction SilentlyContinue)) {
    Add-DnsServerResourceRecordPtr -ZoneName $ZoneInverse -Name '11' -PtrDomainName "DC02.$Domaine"
    Write-Host "PTR 192.168.20.11 -> DC02.$Domaine ajoute" -ForegroundColor Green
} else { Write-Host "PTR 192.168.20.11 deja present" }

# ---------------- 4. Option DHCP 006 sur DC01 ----------------
Write-Host "`n=== 4. Option DHCP 006 (serveurs DNS distribues aux postes) ===" -ForegroundColor Cyan
Invoke-Command -ComputerName "DC01.$Domaine" -ArgumentList $ScopeId, $IPDC01, $IPDC02 -ScriptBlock {
    param($scope, $a, $b)
    Set-DhcpServerv4OptionValue -ScopeId $scope -DnsServer $a, $b
}
$opt006 = Invoke-Command -ComputerName "DC01.$Domaine" -ArgumentList $ScopeId -ScriptBlock {
    param($scope) (Get-DhcpServerv4OptionValue -ScopeId $scope -OptionId 6).Value }
Write-Host "Option 006 : $($opt006 -join ', ')"

# ---------------- 5. Replication multimaitre ----------------
Write-Host "`n=== 5. Replication : ecriture sur DC02, lecture sur DC01 ===" -ForegroundColor Cyan
repadmin /syncall DC02 /AdeP | Out-Null
if (-not (Get-ADUser -Filter "SamAccountName -eq '$CompteTest'" -Server "DC02.$Domaine")) {
    New-ADUser -Name $CompteTest -SamAccountName $CompteTest -Path "OU=Informatique,DC=asrcorp,DC=local" `
               -Description 'Compte de test de replication (supprime automatiquement)' -Enabled $false -Server "DC02.$Domaine"
    Write-Host "Compte $CompteTest cree sur DC02"
}
repadmin /syncall DC02 /AdeP | Out-Null
Start-Sleep -Seconds 5
Test-Etape "Compte $CompteTest cree sur DC02 visible sur DC01" {
    [bool](Get-ADUser -Filter "SamAccountName -eq '$CompteTest'" -Server "DC01.$Domaine") }
Remove-ADUser -Identity $CompteTest -Server "DC02.$Domaine" -Confirm:$false
repadmin /syncall DC02 /AdeP | Out-Null
Write-Host "Compte $CompteTest supprime (la suppression est elle aussi repliquee)"

# ---------------- 6. Etat de la replication, controleurs, FSMO ----------------
Write-Host "`n=== repadmin /replsummary ===" -ForegroundColor Cyan
repadmin /replsummary

Write-Host "=== Controleurs de domaine ===" -ForegroundColor Cyan
Get-ADDomainController -Filter * | Sort-Object Name |
    Format-Table Name, IPv4Address, IsGlobalCatalog, Site, OperatingSystem -AutoSize

Write-Host "=== Roles FSMO (netdom query fsmo) ===" -ForegroundColor Cyan
netdom query fsmo

Write-Host "`n=== Zones DNS presentes sur DC02 ===" -ForegroundColor Cyan
Get-DnsServerZone | Where-Object { -not $_.IsAutoCreated } | Format-Table ZoneName, ZoneType, IsDsIntegrated -AutoSize

Write-Host "=== dcdiag /q sur DC02 (complet dans C:\Logs\dcdiag_DC02.txt) ===" -ForegroundColor Cyan
dcdiag /v | Out-File C:\Logs\dcdiag_DC02.txt -Encoding utf8
dcdiag /q

# ---------------- Controles ----------------
Write-Host "`n=== Controles ===" -ForegroundColor Cyan
Test-Etape "2 controleurs de domaine, tous deux catalogue global" {
    $dcs = @(Get-ADDomainController -Filter *)
    $dcs.Count -eq 2 -and -not ($dcs | Where-Object { -not $_.IsGlobalCatalog }) }
Test-Etape "Aucun echec de replication (repadmin /showrepl)" {
    $lignes = repadmin /showrepl * /csv | ConvertFrom-Csv
    $lignes.Count -gt 0 -and -not ($lignes | Where-Object { [int]$_.'Number of Failures' -gt 0 }) }
Test-Etape "Zone $Domaine et zone inverse repliquees sur DC02" {
    (Get-DnsServerZone -Name $Domaine).IsDsIntegrated -and [bool](Get-DnsServerZone -Name $ZoneInverse -ErrorAction SilentlyContinue) }
Test-Etape "DC02 repond en DNS : DC01.$Domaine -> $IPDC01" {
    (Resolve-DnsName "DC01.$Domaine" -Type A -Server $IPDC02).IPAddress -contains $IPDC01 }
Test-Etape "GPO repliquees dans le SYSVOL de DC02 (meme nombre que sur DC01)" {
    @(Get-ChildItem "\\DC02\SYSVOL\$Domaine\Policies" -Directory -Filter '{*').Count -eq
    @(Get-ChildItem "\\DC01\SYSVOL\$Domaine\Policies" -Directory -Filter '{*').Count }
Test-Etape "Fond d'ecran et package 7-Zip presents dans NETLOGON de DC02" {
    (Test-Path "\\DC02\NETLOGON\asrcorp_wallpaper.jpg") -and [bool](Get-ChildItem "\\DC02\NETLOGON\Logiciels" -Filter '7z*.msi') }
Test-Etape "Option DHCP 006 = $IPDC01, $IPDC02" { ($opt006 -join ',') -eq "$IPDC01,$IPDC02" }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran (test n9), puis prendre l'instantane 'DC02_promu' sur les 3 VM." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : attendre 5 minutes et relancer ; si le KO persiste, envoyer C:\Logs\10_verification_DC02.log." -ForegroundColor Red
}
