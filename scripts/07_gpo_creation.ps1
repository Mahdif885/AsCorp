<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 4 (partie B) : creation et liaison des 8 GPO, parametres des GPO 2, 4, 6 et 8.

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur",
    APRES 04_structure.ps1 (les OU doivent exister).
    Placer dans le MEME dossier que ce script : asrcorp_wallpaper.jpg et le package 7-Zip (.msi).
      1. copie le fond d'ecran et le .msi dans NETLOGON (lisible par tous les postes et utilisateurs
         du domaine, et replique automatiquement sur DC02 en semaine 3)
      2. cree les 8 GPO du cahier des charges (un objectif = une GPO)
      3. lie chaque GPO a sa cible (domaine ou OU)
      4. configure par script les GPO a base de registre :
           GPO 2 fond d'ecran + ecran de veille verrouille a 10 min
           GPO 4 interdiction du Panneau de configuration et des Parametres
           GPO 6 blocage des supports de stockage amovibles
           GPO 8 banniere de connexion
    Les GPO 1 (mots de passe), 3 (lecteurs), 5 (redirection) et 7 (logiciel) sont creees et liees ici,
    mais leurs parametres se font dans la console GPMC (pas d'applet PowerShell pour ces extensions).
    Le script peut etre relance sans risque.
    Journal : C:\Logs\07_gpo_creation.log
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC01') {
    throw "Ce script doit etre lance sur DC01 (machine actuelle : $env:COMPUTERNAME)."
}

$Domaine = (Get-ADDomain).DNSRoot                  # asrcorp.local
$DN      = (Get-ADDomain).DistinguishedName        # DC=asrcorp,DC=local

# ---------------- Parametres ----------------
$FondEcran    = 'asrcorp_wallpaper.jpg'
$Netlogon     = "C:\Windows\SYSVOL\sysvol\$Domaine\scripts"       # = \\asrcorp.local\NETLOGON
$UncNetlogon  = "\\$Domaine\NETLOGON"
$UncFondEcran = "$UncNetlogon\$FondEcran"
$DelaiVeille  = 600                                               # secondes (10 minutes)

$OUUtilisateurs = 'Direction', 'Informatique', 'Comptabilite', 'Ressources_Humaines' | ForEach-Object { "OU=$_,$DN" }
$OUCompta       = "OU=Comptabilite,$DN"
$OUOrdinateurs  = "OU=Ordinateurs,$DN"

# Catalogue du cahier des charges (section 4.4 B) : nom -> cibles de liaison
$GPOs = [ordered]@{
    'GPO_Securite_MotsDePasse'       = @{ Cibles = @($DN);           Objet = 'Longueur 10, complexite, historique 5, verrouillage a 5 echecs' }
    'GPO_Environnement_Bureau'       = @{ Cibles = $OUUtilisateurs;  Objet = 'Fond d ecran impose, ecran de veille verrouille a 10 min' }
    'GPO_Mappage_Lecteurs'           = @{ Cibles = $OUUtilisateurs;  Objet = 'Lecteurs Z: (Commun) et P: (Prive)' }
    'GPO_Restriction_PanneauConfig'  = @{ Cibles = @($OUCompta);     Objet = 'Interdiction du Panneau de configuration et des Parametres' }
    'GPO_Redirection_Dossiers'       = @{ Cibles = $OUUtilisateurs;  Objet = 'Documents et Bureau vers \\DC01\Partages\Perso\%username%' }
    'GPO_Securite_Peripheriques'     = @{ Cibles = @($OUOrdinateurs); Objet = 'Blocage des supports de stockage amovibles (USB)' }
    'GPO_Deploiement_Logiciel'       = @{ Cibles = @($OUOrdinateurs); Objet = 'Installation assignee de 7-Zip (.msi)' }
    'GPO_Banniere_Connexion'         = @{ Cibles = @($DN);           Objet = 'Message d avertissement avant l ouverture de session' }
}

$BanniereTitre = 'AsrCorp - Acces reserve'
$BanniereTexte = "Ce systeme d'information est la propriete d'AsrCorp. Son usage est strictement professionnel et reserve aux personnes autorisees. Les connexions et les activites sont journalisees et peuvent etre controlees. Tout acces non autorise est interdit et passible de poursuites."

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\07_gpo_creation.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# Ecrit une valeur de registre dans une GPO (HKCU = partie Utilisateur, HKLM = partie Ordinateur).
function Set-Valeur($Gpo, $Cle, $Nom, $Type, $Valeur) {
    Set-GPRegistryValue -Name $Gpo -Key $Cle -ValueName $Nom -Type $Type -Value $Valeur | Out-Null
    Write-Host ("  {0}\{1} = {2}" -f $Cle, $Nom, $Valeur)
}

# ---------------- 1. Fichiers dans NETLOGON ----------------
Write-Host "`n=== 1. Fichiers sources dans NETLOGON ===" -ForegroundColor Cyan
$srcFond = Join-Path $PSScriptRoot $FondEcran
if (Test-Path $srcFond) {
    Copy-Item $srcFond -Destination $Netlogon -Force
    Write-Host "Fond d'ecran copie : $UncFondEcran" -ForegroundColor Green
} elseif (-not (Test-Path "$Netlogon\$FondEcran")) {
    Write-Warning "$FondEcran introuvable a cote du script : le copier dans $PSScriptRoot puis relancer."
}

$msi = Get-ChildItem -Path $PSScriptRoot -Filter '7z*.msi' | Select-Object -First 1
New-Item -ItemType Directory -Path "$Netlogon\Logiciels" -Force | Out-Null
if ($msi) {
    Copy-Item $msi.FullName -Destination "$Netlogon\Logiciels" -Force
    Write-Host "Package copie : $UncNetlogon\Logiciels\$($msi.Name)" -ForegroundColor Green
} elseif (-not (Get-ChildItem "$Netlogon\Logiciels" -Filter '7z*.msi')) {
    Write-Warning "Aucun fichier 7z*.msi a cote du script : le copier dans $PSScriptRoot puis relancer."
}

# ---------------- 2. Creation des 8 GPO ----------------
Write-Host "`n=== 2. Creation des GPO ===" -ForegroundColor Cyan
foreach ($nom in $GPOs.Keys) {
    if (Get-GPO -Name $nom -ErrorAction SilentlyContinue) {
        Write-Host "$nom existe deja"
    } else {
        New-GPO -Name $nom -Comment $GPOs[$nom].Objet | Out-Null
        Write-Host "$nom creee" -ForegroundColor Green
    }
}

# ---------------- 3. Liaisons ----------------
Write-Host "`n=== 3. Liaison des GPO a leurs cibles ===" -ForegroundColor Cyan
foreach ($nom in $GPOs.Keys) {
    foreach ($cible in $GPOs[$nom].Cibles) {
        $liens = (Get-GPInheritance -Target $cible).GpoLinks.DisplayName
        if ($liens -contains $nom) {
            Write-Host "$nom deja liee a $cible"
        } else {
            New-GPLink -Name $nom -Target $cible -LinkEnabled Yes | Out-Null
            Write-Host "$nom -> $cible" -ForegroundColor Green
        }
    }
}
# La GPO des mots de passe doit passer AVANT la "Default Domain Policy" : ordre de liaison 1 = prioritaire.
Set-GPLink -Name 'GPO_Securite_MotsDePasse' -Target $DN -Order 1 | Out-Null
Write-Host "GPO_Securite_MotsDePasse placee en ordre 1 sur le domaine (prioritaire sur Default Domain Policy)"

# ---------------- 4. Parametres par registre ----------------
Write-Host "`n=== 4. Parametres des GPO 2, 4, 6 et 8 ===" -ForegroundColor Cyan

Write-Host "GPO_Environnement_Bureau (utilisateur)" -ForegroundColor Green
$cle = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\System'
Set-Valeur 'GPO_Environnement_Bureau' $cle 'Wallpaper'      String $UncFondEcran
Set-Valeur 'GPO_Environnement_Bureau' $cle 'WallpaperStyle' String '4'            # 4 = Remplir (Fill)
$cle = 'HKCU\Software\Policies\Microsoft\Windows\Control Panel\Desktop'
Set-Valeur 'GPO_Environnement_Bureau' $cle 'ScreenSaveActive'    String '1'
Set-Valeur 'GPO_Environnement_Bureau' $cle 'ScreenSaveTimeOut'   String "$DelaiVeille"
Set-Valeur 'GPO_Environnement_Bureau' $cle 'ScreenSaverIsSecure' String '1'       # mot de passe a la reprise
Set-Valeur 'GPO_Environnement_Bureau' $cle 'SCRNSAVE.EXE'        String 'scrnsave.scr'

Write-Host "GPO_Restriction_PanneauConfig (utilisateur)" -ForegroundColor Green
Set-Valeur 'GPO_Restriction_PanneauConfig' 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoControlPanel' DWord 1

Write-Host "GPO_Securite_Peripheriques (ordinateur)" -ForegroundColor Green
Set-Valeur 'GPO_Securite_Peripheriques' 'HKLM\Software\Policies\Microsoft\Windows\RemovableStorageDevices' 'Deny_All' DWord 1

Write-Host "GPO_Banniere_Connexion (ordinateur)" -ForegroundColor Green
$cle = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\System'
Set-Valeur 'GPO_Banniere_Connexion' $cle 'legalnoticecaption' String $BanniereTitre
Set-Valeur 'GPO_Banniere_Connexion' $cle 'legalnoticetext'    String $BanniereTexte

# ---------------- 5. Recapitulatif ----------------
Write-Host "`n=== Recapitulatif : GPO liees par cible ===" -ForegroundColor Cyan
$recap = foreach ($cible in @($DN) + $OUUtilisateurs + $OUOrdinateurs) {
    foreach ($lien in (Get-GPInheritance -Target $cible).GpoLinks) {
        [pscustomobject]@{ Cible = ($cible -replace ",$DN$" -replace "^$DN$", 'Domaine')
                           Ordre = $lien.Order; GPO = $lien.DisplayName; Active = $lien.Enabled }
    }
}
$recap | Format-Table -AutoSize

Write-Host "=== Controles ===" -ForegroundColor Cyan
Test-Etape "8 GPO du cahier des charges presentes" {
    -not ($GPOs.Keys | Where-Object { -not (Get-GPO -Name $_ -ErrorAction SilentlyContinue) }) }
Test-Etape "Chaque GPO est liee a toutes ses cibles (17 liaisons)" {
    -not ($GPOs.Keys | ForEach-Object { $n = $_; $GPOs[$n].Cibles | Where-Object {
        (Get-GPInheritance -Target $_).GpoLinks.DisplayName -notcontains $n } }) }
Test-Etape "GPO_Securite_MotsDePasse en ordre 1 sur le domaine" {
    ((Get-GPInheritance -Target $DN).GpoLinks | Where-Object Order -eq 1).DisplayName -eq 'GPO_Securite_MotsDePasse' }
Test-Etape "Fond d'ecran present dans NETLOGON" { Test-Path "$Netlogon\$FondEcran" }
Test-Etape "Package 7-Zip .msi present dans NETLOGON\Logiciels" {
    [bool](Get-ChildItem "$Netlogon\Logiciels" -Filter '7z*.msi') }
Test-Etape "Parametres de registre ecrits dans les GPO 2, 4, 6 et 8" {
    (Get-GPRegistryValue -Name 'GPO_Environnement_Bureau' -Key 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\System' -ValueName Wallpaper).Value -eq $UncFondEcran -and
    (Get-GPRegistryValue -Name 'GPO_Restriction_PanneauConfig' -Key 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' -ValueName NoControlPanel).Value -eq 1 -and
    (Get-GPRegistryValue -Name 'GPO_Securite_Peripheriques' -Key 'HKLM\Software\Policies\Microsoft\Windows\RemovableStorageDevices' -ValueName Deny_All).Value -eq 1 -and
    [bool](Get-GPRegistryValue -Name 'GPO_Banniere_Connexion' -Key 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\System' -ValueName legalnoticetext).Value }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran. Les GPO 1, 3, 5 et 7 restent a parametrer dans GPMC." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\07_gpo_creation.log avant de continuer." -ForegroundColor Red
}
