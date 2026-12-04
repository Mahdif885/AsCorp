<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 3 (partie B) : jonction de CLIENT01 au domaine asrcorp.local.

.DESCRIPTION
    A executer sur le poste CLIENT (Windows 11), connecte avec le compte local AdminLocal,
    dans PowerShell lance "en tant qu'administrateur". DC01 doit etre demarre.
      1. verifie les prerequis : adresse 192.168.20.x, DNS = 192.168.20.10, DC01 joignable,
         enregistrements SRV du domaine resolus
      2. mesure l'ecart d'horloge avec DC01 (Kerberos tolere 5 minutes) et le corrige si besoin
      3. renomme le poste en CLIENT01 et le joint au domaine en une seule operation, puis redemarre
    RELANCER le script apres le redemarrage : il detecte que le poste est deja membre du domaine
    et affiche uniquement les verifications (canal securise, source de temps) a capturer.
    Journal : C:\Logs\03b_jonction_CLIENT01.log
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

# ---------------- Parametres (cahier des charges, sections 3.2 et 4.3) ----------------
$Domaine     = 'asrcorp.local'
$NomClient   = 'CLIENT01'
$IPDC        = '192.168.20.10'
$CompteAdmin = 'ASRCORP\Administrator'   # Windows en anglais : Administrator (et non Administrateur)
$EcartMax    = 300                       # secondes (limite Kerberos : 5 minutes)

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\03b_jonction_CLIENT01.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# Mesure l'ecart d'horloge (en secondes) entre ce poste et DC01 ; $null si DC01 ne repond pas.
function Get-EcartHorloge {
    $sortie = w32tm /stripchart /computer:$IPDC /samples:3 /dataonly
    $m = $sortie | Select-String '([+-]\d+[\.,]\d+)s' | Select-Object -Last 1
    if (-not $m) { return $null }
    $texte = $m.Matches[0].Groups[1].Value.Replace(',', '.')
    return [double]::Parse($texte, [cultureinfo]::InvariantCulture)
}

# ---------------- 0. Deja membre du domaine ? -> verifications seulement ----------------
$cs = Get-CimInstance Win32_ComputerSystem
if ($cs.PartOfDomain -and $cs.Domain -eq $Domaine) {
    Write-Host "`n=== Poste deja membre de $Domaine : verifications ===" -ForegroundColor Cyan
    Write-Host "Nom du poste : $env:COMPUTERNAME    Session : $(whoami)"
    Test-Etape "Nom du poste = $NomClient" { $env:COMPUTERNAME -eq $NomClient }
    Test-Etape "Canal securise avec le domaine (Test-ComputerSecureChannel)" { Test-ComputerSecureChannel }
    Test-Etape "Controleur de domaine localise (nltest /dsgetdc)" {
        nltest /dsgetdc:$Domaine | Out-Host; $LASTEXITCODE -eq 0 }
    Write-Host "Source de temps (attendu : DC01.$Domaine) : $(w32tm /query /source)"
    Stop-Transcript
    Write-Host "`nCapturer cet ecran (test n3 du tableau de recette)." -ForegroundColor Yellow
    return
}

# ---------------- 1. Prerequis reseau et DNS ----------------
Write-Host "`n=== Prerequis reseau et DNS ===" -ForegroundColor Cyan
Test-Etape "Adresse IP dans 192.168.20.0/24 (bail DHCP)" {
    [bool](Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -like '192.168.20.*') }
Test-Etape "Serveur DNS du poste = $IPDC" {
    (Get-DnsClientServerAddress -AddressFamily IPv4).ServerAddresses -contains $IPDC }
Test-Etape "DC01 joignable (ping $IPDC)" { Test-Connection $IPDC -Count 2 -Quiet }
Test-Etape "SRV _ldap._tcp.dc._msdcs.$Domaine resolu" {
    [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domaine" -Type SRV) }

if ($script:Echecs -gt 0) {
    Stop-Transcript
    throw "Prerequis non remplis ($($script:Echecs) [KO]) : verifier que DC01 est demarre, que la carte est sur 'lan-ad', puis ipconfig /renew."
}

# ---------------- 2. Ecart d'horloge avec DC01 ----------------
Write-Host "`n=== Ecart d'horloge avec DC01 ===" -ForegroundColor Cyan
$ecart = Get-EcartHorloge
if ($null -eq $ecart) {
    Stop-Transcript
    throw "DC01 ne repond pas en NTP (w32tm /stripchart) : verifier le service w32time sur DC01."
}
if ([Math]::Abs($ecart) -gt $EcartMax) {
    Write-Warning "Ecart de $ecart s (> $EcartMax s) : resynchronisation sur DC01..."
    Start-Service w32time
    w32tm /config /manualpeerlist:"$IPDC,0x8" /syncfromflags:manual /update | Out-Null
    w32tm /resync /force | Out-Null
    Start-Sleep -Seconds 5
    $ecart = Get-EcartHorloge
}
Test-Etape "Ecart d'horloge = $ecart s (limite Kerberos : $EcartMax s)" {
    $null -ne $ecart -and [Math]::Abs($ecart) -le $EcartMax }
if ($script:Echecs -gt 0) {
    Stop-Transcript
    throw "Horloge non synchronisee : regler l'heure du poste manuellement puis relancer le script."
}

# ---------------- 3. Renommage + jonction au domaine ----------------
Write-Host "`n=== Jonction au domaine $Domaine ===" -ForegroundColor Cyan
Write-Host "Saisir le mot de passe de $CompteAdmin dans la fenetre qui s'ouvre." -ForegroundColor Yellow
$cred = Get-Credential -UserName $CompteAdmin -Message "Compte autorise a joindre un poste au domaine $Domaine"

$parametres = @{ DomainName = $Domaine; Credential = $cred; Force = $true }
if ($env:COMPUTERNAME -ne $NomClient) { $parametres.NewName = $NomClient }   # renommage dans la meme operation

Add-Computer @parametres
Write-Host "[OK] Poste joint a $Domaine sous le nom $NomClient" -ForegroundColor Green

Stop-Transcript
Write-Host "Redemarrage dans 10 secondes. Ensuite : ouvrir une session, relancer ce script pour les verifications." -ForegroundColor Yellow
Start-Sleep -Seconds 10
Restart-Computer -Force
