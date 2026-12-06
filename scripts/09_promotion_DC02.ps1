<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 6 (partie B) : promotion de DC02 en controleur de domaine supplementaire.

.DESCRIPTION
    A executer sur DC02 APRES 08_preparation_DC02.ps1 (DC02 renomme, IP 192.168.20.11, DNS 192.168.20.10),
    connecte avec le compte Administrator LOCAL, dans PowerShell "en tant qu'administrateur".
    DC01 doit etre demarre.
      1. verifie les prerequis (nom, IP statique, DNS vers DC01, domaine joignable, horloge)
      2. installe le role AD DS + les outils d'administration
      3. demande le compte ASRCORP\Administrator (autorise a ajouter un controleur) et le mot de passe DSRM
      4. lance le test de prerequis officiel (Test-ADDSDomainControllerInstallation) et s'arrete en cas d'erreur
      5. promeut DC02 : controleur supplementaire du domaine asrcorp.local, DNS integre, catalogue global,
         premiere replication depuis DC01
    Le serveur REDEMARRE automatiquement a la fin. Se reconnecter ensuite avec ASRCORP\Administrator
    (le compte local n'existe plus sur un controleur de domaine), attendre 5 minutes,
    puis lancer 10_verification_DC02.ps1.
    Journal : C:\Logs\09_promotion_DC02.log
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$Domaine   = 'asrcorp.local'
$IPServeur = '192.168.20.11'
$IPDC01    = '192.168.20.10'
$Source    = "DC01.$Domaine"
$Site      = 'Default-First-Site-Name'
$EcartMax  = 300

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\09_promotion_DC02.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# ---------------- 1. Prerequis ----------------
Write-Host "`n=== 1. Prerequis ===" -ForegroundColor Cyan
Test-Etape "Nom du serveur = DC02" { $env:COMPUTERNAME -eq 'DC02' }
$ip = Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -eq $IPServeur
Test-Etape "Adresse $IPServeur statique" { $ip -and $ip.PrefixOrigin -eq 'Manual' }
Test-Etape "DNS de la carte = $IPDC01 (DC01)" {
    (Get-DnsClientServerAddress -InterfaceIndex $ip.InterfaceIndex -AddressFamily IPv4).ServerAddresses -contains $IPDC01 }
Test-Etape "DC01 joignable (ping $IPDC01)" { Test-Connection $IPDC01 -Count 2 -Quiet }
Test-Etape "SRV _ldap._tcp.dc._msdcs.$Domaine resolu" {
    [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domaine" -Type SRV) }
$ecart = $null
$m = w32tm /stripchart /computer:$IPDC01 /samples:3 /dataonly | Select-String '([+-]\d+[\.,]\d+)s' | Select-Object -Last 1
if ($m) { $ecart = [double]::Parse($m.Matches[0].Groups[1].Value.Replace(',', '.'), [cultureinfo]::InvariantCulture) }
Test-Etape "Ecart d'horloge avec DC01 = $ecart s (limite $EcartMax s)" {
    $null -ne $ecart -and [Math]::Abs($ecart) -le $EcartMax }

if ($script:Echecs -gt 0) {
    Stop-Transcript
    throw "$($script:Echecs) prerequis [KO] : relancer d'abord 08_preparation_DC02.ps1 (DC01 doit etre demarre)."
}

# ---------------- 2. Role AD DS ----------------
Write-Host "`n=== 2. Installation du role AD DS ===" -ForegroundColor Cyan
$res = Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
Write-Host "Installation AD DS : $($res.ExitCode)" -ForegroundColor Green
Import-Module ADDSDeployment

# ---------------- 3. Identifiants ----------------
Write-Host "`n=== 3. Identifiants ===" -ForegroundColor Cyan
Write-Host "Fenetre 1 : mot de passe de ASRCORP\Administrator (compte du domaine, celui de DC01)." -ForegroundColor Yellow
$cred = Get-Credential -UserName 'ASRCORP\Administrator' -Message "Compte autorise a ajouter un controleur au domaine $Domaine"
Write-Host "Mot de passe DSRM de DC02 (mode de restauration). Peut etre le meme que celui de DC01 ; a noter dans le fichier d'identifiants." -ForegroundColor Yellow
$dsrm = Read-Host -AsSecureString "Mot de passe DSRM"

$parametres = @{
    DomainName                    = $Domaine
    Credential                    = $cred
    SiteName                      = $Site
    ReplicationSourceDC           = $Source       # premiere copie de l'annuaire prise sur DC01
    InstallDns                    = $true         # DC02 devient aussi serveur DNS (zones integrees AD)
    NoGlobalCatalog               = $false        # catalogue global : indispensable pour l'ouverture de session si DC01 est arrete
    DatabasePath                  = 'C:\Windows\NTDS'
    LogPath                       = 'C:\Windows\NTDS'
    SysvolPath                    = 'C:\Windows\SYSVOL'
    SafeModeAdministratorPassword = $dsrm
}

# ---------------- 4. Test des prerequis officiel ----------------
Write-Host "`n=== 4. Test-ADDSDomainControllerInstallation ===" -ForegroundColor Cyan
$tests = Test-ADDSDomainControllerInstallation @parametres -WarningAction SilentlyContinue
$tests | Format-Table Status, Message -AutoSize -Wrap
if ($tests | Where-Object Status -eq 'Error') {
    Stop-Transcript
    throw "Le test de prerequis signale une erreur (voir ci-dessus) : envoyer C:\Logs\09_promotion_DC02.log."
}
Write-Host "[OK] Prerequis de promotion valides" -ForegroundColor Green

# ---------------- 5. Promotion ----------------
Write-Host "`n=== 5. Promotion de DC02 (10 a 20 minutes, redemarrage automatique) ===" -ForegroundColor Cyan
Stop-Transcript   # le serveur redemarre a la fin de la commande suivante
Install-ADDSDomainController @parametres -NoRebootOnCompletion:$false -Force
