<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 6 (partie A) : preparation du second controleur DC02 (Windows Server 2022).

.DESCRIPTION
    A executer UNE fois sur la VM DC02 fraichement installee (installation neuve depuis l'ISO, JAMAIS un
    clone de DC01), connecte avec le compte Administrator LOCAL, dans PowerShell "en tant qu'administrateur".
    DC01 doit etre demarre.
      1. deplace le lecteur CD/DVD sur R:
      2. fixe l'adresse IP statique 192.168.20.11/24, passerelle 192.168.20.1,
         DNS 192.168.20.10 (DC01) : DC02 doit trouver le domaine existant pour etre promu
      3. regle le fuseau horaire et active le Bureau a distance
      4. verifie que DC01 et le domaine asrcorp.local sont joignables (ping, SRV _ldap)
      5. synchronise l'horloge sur DC01 (Kerberos tolere 5 minutes d'ecart)
      6. renomme le serveur en DC02 puis redemarre
    Journal : C:\Logs\08_preparation_DC02.log

.NOTES
    Apres le redemarrage : prendre l'instantane VirtualBox "DC02_pret", puis lancer 09_promotion_DC02.ps1.
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

# ---------------- Parametres (cahier des charges, section 3.2) ----------------
$NomServeur    = 'DC02'
$AdresseIP     = '192.168.20.11'
$Prefixe       = 24
$Passerelle    = '192.168.20.1'
$IPDC01        = '192.168.20.10'
$Domaine       = 'asrcorp.local'
$FuseauHoraire = 'W. Central Africa Standard Time'
$EcartMax      = 300

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\08_preparation_DC02.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

if ($env:COMPUTERNAME -eq 'DC01') { throw "Ce script est pour DC02 : vous etes sur DC01." }
if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    throw "Cette machine est deja membre d'un domaine : DC02 doit etre une installation neuve (pas un clone)."
}

# ---------------- 1. Lecteur CD/DVD -> R: ----------------
$cd = Get-CimInstance Win32_Volume -Filter 'DriveType=5' | Select-Object -First 1
if ($cd -and $cd.DriveLetter -ne 'R:') {
    Set-CimInstance -InputObject $cd -Property @{ DriveLetter = 'R:' }
    Write-Host "Lecteur optique deplace sur R:" -ForegroundColor Green
}

# ---------------- 2. Adresse IP statique ----------------
$carte = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
if (-not $carte) { throw "Aucune carte reseau active : verifier que la VM est sur le reseau interne 'lan-ad'." }

Set-NetIPInterface -InterfaceIndex $carte.ifIndex -Dhcp Disabled
Get-NetIPAddress -InterfaceIndex $carte.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Remove-NetIPAddress -Confirm:$false
Get-NetRoute -InterfaceIndex $carte.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Remove-NetRoute -Confirm:$false
New-NetIPAddress -InterfaceIndex $carte.ifIndex -IPAddress $AdresseIP -PrefixLength $Prefixe `
                 -DefaultGateway $Passerelle | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $carte.ifIndex -ServerAddresses $IPDC01
Write-Host "IP $AdresseIP/$Prefixe, passerelle $Passerelle, DNS $IPDC01 sur '$($carte.Name)'" -ForegroundColor Green
Start-Sleep -Seconds 5      # laisser la carte se reconfigurer

# ---------------- 3. Fuseau horaire + RDP ----------------
Set-TimeZone -Id $FuseauHoraire
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28752'
Write-Host "Fuseau horaire : $((Get-TimeZone).DisplayName) ; Bureau a distance active" -ForegroundColor Green

# ---------------- 4. Joignabilite du domaine ----------------
Write-Host "`n=== Joignabilite de DC01 et du domaine ===" -ForegroundColor Cyan
Test-Etape "DC01 joignable (ping $IPDC01)" { Test-Connection $IPDC01 -Count 2 -Quiet }
Test-Etape "Resolution DC01.$Domaine -> $IPDC01" {
    (Resolve-DnsName "DC01.$Domaine" -Type A).IPAddress -contains $IPDC01 }
Test-Etape "SRV _ldap._tcp.dc._msdcs.$Domaine resolu" {
    [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domaine" -Type SRV) }

# ---------------- 5. Horloge ----------------
Write-Host "`n=== Synchronisation de l'horloge sur DC01 ===" -ForegroundColor Cyan
Set-Service w32time -StartupType Automatic
Start-Service w32time
w32tm /config /manualpeerlist:"$IPDC01,0x8" /syncfromflags:manual /update | Out-Null
w32tm /resync /force | Out-Null
Start-Sleep -Seconds 5
$ecart = $null
$m = w32tm /stripchart /computer:$IPDC01 /samples:3 /dataonly | Select-String '([+-]\d+[\.,]\d+)s' | Select-Object -Last 1
if ($m) { $ecart = [double]::Parse($m.Matches[0].Groups[1].Value.Replace(',', '.'), [cultureinfo]::InvariantCulture) }
Test-Etape "Ecart d'horloge avec DC01 = $ecart s (limite $EcartMax s)" {
    $null -ne $ecart -and [Math]::Abs($ecart) -le $EcartMax }

if ($script:Echecs -gt 0) {
    Stop-Transcript
    throw "$($script:Echecs) controle(s) [KO] : corriger avant de renommer (DC01 demarre ? carte sur 'lan-ad' ?). Le script peut etre relance."
}

# ---------------- 6. Nom du serveur + redemarrage ----------------
Stop-Transcript
if ($env:COMPUTERNAME -ne $NomServeur) {
    Write-Host "`nRenommage en $NomServeur et redemarrage dans 10 secondes..." -ForegroundColor Yellow
    Rename-Computer -NewName $NomServeur -Force
    Start-Sleep -Seconds 10
    Restart-Computer -Force
} else {
    Write-Host "Le serveur s'appelle deja $NomServeur : aucun redemarrage necessaire." -ForegroundColor Green
}
