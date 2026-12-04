<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 5 : serveur de fichiers (partages, permissions NTFS AGDLP, ABE, quotas et filtrage FSRM).

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur",
    APRES 04_structure.ps1 (les groupes DL_Partage_* doivent exister).
      1. cree l'arborescence D:\Partages\{Commun, Direction, Comptabilite, RH, Perso}
      2. pose les permissions NTFS : heritage desactive, droits donnes UNIQUEMENT aux groupes DL_*
         (+ Admins du domaine et SYSTEM en controle total). Aucun utilisateur, aucun groupe GG_*.
      3. cree les partages SMB (Partages, Commun, Direction, Comptabilite, RH, Perso) avec
         l'enumeration basee sur l'acces (ABE)
      4. installe FSRM, cree le quota strict 500 Mo (alerte a 85 %) applique automatiquement a chaque
         sous-dossier de Perso, et le filtre bloquant .mp3 / .mp4 / .avi sur tout D:\Partages
      5. affiche un recapitulatif et des controles a capturer
    Le script peut etre relance sans risque : il remet les permissions dans l'etat voulu et ne
    recree pas ce qui existe deja.
    Journal : C:\Logs\06_serveur_fichiers.log

.NOTES
    Permissions de partage : "Utilisateurs authentifies = Modifier". Le vrai controle d'acces est fait
    par NTFS (bonne pratique : une seule couche a administrer).
    Dossier Perso : modele Microsoft pour la redirection de dossiers. Les membres de DL_Partage_Perso_RW
    peuvent seulement creer LEUR sous-dossier ; ils en deviennent proprietaires (CREATEUR PROPRIETAIRE)
    et ne voient pas ceux des autres.
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC01') {
    throw "Ce script doit etre lance sur DC01 (machine actuelle : $env:COMPUTERNAME)."
}
if (-not (Test-Path D:\)) { throw "Le volume D: est introuvable (voir 01_preparation_DC01.ps1)." }

# ---------------- Parametres (cahier des charges, section 4.5) ----------------
$Racine  = 'D:\Partages'
$NetBIOS = (Get-ADDomain).NetBIOSName                         # ASRCORP

# Dossier -> groupes DL_* autorises et niveau de droit NTFS
$Dossiers = [ordered]@{
    'Commun'       = @{ 'DL_Partage_Commun_R' = 'ReadAndExecute'; 'DL_Partage_Commun_RW' = 'Modify' }
    'Direction'    = @{ 'DL_Partage_Direction_RW' = 'Modify' }
    'Comptabilite' = @{ 'DL_Partage_Compta_RW' = 'Modify' }
    'RH'           = @{ 'DL_Partage_RH_RW' = 'Modify' }
}
$GroupePerso = 'DL_Partage_Perso_RW'

$QuotaModele  = 'AsrCorp_Perso_500Mo'
$QuotaTaille  = 500MB
$QuotaAlerte  = 85
$FiltreGroupe = 'AsrCorp_Audio_Video'
$FiltreMotifs = '*.mp3', '*.mp4', '*.avi'

# Identites "bien connues" designees par leur SID : independant de la langue de Windows.
$SidSysteme   = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-18'    # SYSTEM
$SidAuth      = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-11'    # Authenticated Users
$SidCreateur  = New-Object System.Security.Principal.SecurityIdentifier 'S-1-3-0'     # CREATOR OWNER
$SidAdminsLoc = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-544' # BUILTIN\Administrators
$SidAdminsDom = New-Object System.Security.Principal.SecurityIdentifier "$((Get-ADDomain).DomainSID)-512" # Domain Admins

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\06_serveur_fichiers.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

function Get-GroupeDL($Nom) {
    if (-not (Get-ADGroup -Filter "SamAccountName -eq '$Nom'")) { throw "Groupe $Nom introuvable : lancer 04_structure.ps1." }
    New-Object System.Security.Principal.NTAccount($NetBIOS, $Nom)
}

# Fabrique une regle NTFS "Autoriser". Par defaut elle s'applique au dossier, sous-dossiers et fichiers.
function New-Regle($Identite, $Droits, $Heritage = 'ContainerInherit, ObjectInherit', $Propagation = 'None') {
    New-Object System.Security.AccessControl.FileSystemAccessRule(
        [System.Security.Principal.IdentityReference]$Identite,
        [System.Security.AccessControl.FileSystemRights]$Droits,
        [System.Security.AccessControl.InheritanceFlags]$Heritage,
        [System.Security.AccessControl.PropagationFlags]$Propagation,
        [System.Security.AccessControl.AccessControlType]::Allow)
}

# Remplace TOUTE la liste de controle d'acces du dossier par les regles donnees, heritage coupe.
function Set-Permissions($Chemin, [array]$Regles) {
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)      # $true = heritage desactive ; $false = ne rien conserver
    foreach ($r in $Regles) { $acl.AddAccessRule($r) }
    [System.IO.Directory]::SetAccessControl($Chemin, $acl)
}

# ---------------- 1. Arborescence ----------------
Write-Host "`n=== 1. Arborescence $Racine ===" -ForegroundColor Cyan
foreach ($d in @($Racine) + ($Dossiers.Keys | ForEach-Object { "$Racine\$_" }) + "$Racine\Perso") {
    if (Test-Path $d) { Write-Host "$d existe deja" }
    else { New-Item -ItemType Directory -Path $d | Out-Null; Write-Host "$d cree" -ForegroundColor Green }
}

# ---------------- 2. Permissions NTFS ----------------
Write-Host "`n=== 2. Permissions NTFS (heritage desactive, groupes DL_* uniquement) ===" -ForegroundColor Cyan
$reglesAdmin = @( (New-Regle $SidSysteme 'FullControl'), (New-Regle $SidAdminsDom 'FullControl') )

# Racine : les utilisateurs peuvent seulement la traverser et lister (ce dossier uniquement).
Set-Permissions $Racine ($reglesAdmin + (New-Regle $SidAuth 'ReadAndExecute' 'None'))
Write-Host "$Racine : traversee seule pour les utilisateurs authentifies"

foreach ($nom in $Dossiers.Keys) {
    $regles = $reglesAdmin
    foreach ($groupe in $Dossiers[$nom].Keys) {
        $regles += New-Regle (Get-GroupeDL $groupe) $Dossiers[$nom][$groupe]
        Write-Host ("{0,-26} : {1,-24} = {2}" -f "$Racine\$nom", $groupe, $Dossiers[$nom][$groupe]) -ForegroundColor Green
    }
    Set-Permissions "$Racine\$nom" $regles
}

# Perso : le groupe peut lister et creer un sous-dossier (ce dossier uniquement) ;
# celui qui cree un sous-dossier y obtient le controle total (sous-dossiers et fichiers uniquement).
$droitsPerso = 'ListDirectory, CreateDirectories, Traverse, ReadAttributes, ReadExtendedAttributes, ReadPermissions, Synchronize'
Set-Permissions "$Racine\Perso" ($reglesAdmin + @(
    (New-Regle (Get-GroupeDL $GroupePerso) $droitsPerso 'None'),
    (New-Regle $SidCreateur 'FullControl' 'ContainerInherit, ObjectInherit' 'InheritOnly')
))
Write-Host ("{0,-26} : {1,-24} = creer son sous-dossier" -f "$Racine\Perso", $GroupePerso) -ForegroundColor Green

# ---------------- 3. Partages SMB + ABE ----------------
Write-Host "`n=== 3. Partages SMB avec enumeration basee sur l'acces (ABE) ===" -ForegroundColor Cyan
$nomAdmins = $SidAdminsLoc.Translate([System.Security.Principal.NTAccount]).Value
$nomAuth   = $SidAuth.Translate([System.Security.Principal.NTAccount]).Value
$Partages  = [ordered]@{ 'Partages' = $Racine }
foreach ($nom in @($Dossiers.Keys) + 'Perso') { $Partages[$nom] = "$Racine\$nom" }

foreach ($nom in $Partages.Keys) {
    if (Get-SmbShare -Name $nom -ErrorAction SilentlyContinue) {
        Set-SmbShare -Name $nom -FolderEnumerationMode AccessBased -Force
        Write-Host "\\DC01\$nom existe deja (ABE verifie)"
    } else {
        New-SmbShare -Name $nom -Path $Partages[$nom] -FolderEnumerationMode AccessBased `
                     -FullAccess $nomAdmins -ChangeAccess $nomAuth `
                     -Description "AsrCorp - $nom" | Out-Null
        Write-Host "\\DC01\$nom -> $($Partages[$nom])" -ForegroundColor Green
    }
}

# ---------------- 4. FSRM : quota et filtrage ----------------
Write-Host "`n=== 4. FSRM : quota 500 Mo et filtrage audio/video ===" -ForegroundColor Cyan
$res = Install-WindowsFeature FS-FileServer, FS-Resource-Manager -IncludeManagementTools
Write-Host "Installation FSRM : $($res.ExitCode)"
if ((Get-Service SrmSvc).Status -ne 'Running') { Start-Service SrmSvc; Start-Sleep -Seconds 5 }
Import-Module FileServerResourceManager

# Modele de quota : limite stricte (aucune ecriture au-dela) + avertissement dans le journal a 85 %.
if (-not (Get-FsrmQuotaTemplate | Where-Object Name -eq $QuotaModele)) {
    $action = New-FsrmAction -Type Event -EventType Warning `
        -Body "Quota AsrCorp : [Quota Path] est rempli a [Quota Used Percent] % (limite [Quota Limit MB] Mo). Dernier utilisateur : [Source Io Owner]."
    $seuil  = New-FsrmQuotaThreshold -Percentage $QuotaAlerte -Action $action
    New-FsrmQuotaTemplate -Name $QuotaModele -Size $QuotaTaille -Threshold $seuil `
        -Description "Quota strict 500 Mo, alerte a $QuotaAlerte %" | Out-Null
    Write-Host "Modele de quota $QuotaModele cree" -ForegroundColor Green
} else { Write-Host "Modele de quota $QuotaModele existe deja" }

# Quota automatique : chaque sous-dossier (existant ou futur) de Perso recoit le modele.
if (-not (Get-FsrmAutoQuota | Where-Object Path -eq "$Racine\Perso")) {
    New-FsrmAutoQuota -Path "$Racine\Perso" -Template $QuotaModele | Out-Null
    Write-Host "Quota automatique applique a $Racine\Perso\*" -ForegroundColor Green
} else { Write-Host "Quota automatique deja present sur $Racine\Perso" }

# Filtrage : groupe de fichiers + filtre ACTIF (blocage) sur toute l'arborescence.
if (-not (Get-FsrmFileGroup | Where-Object Name -eq $FiltreGroupe)) {
    New-FsrmFileGroup -Name $FiltreGroupe -IncludePattern $FiltreMotifs | Out-Null
    Write-Host "Groupe de fichiers $FiltreGroupe cree ($($FiltreMotifs -join ', '))" -ForegroundColor Green
} else { Write-Host "Groupe de fichiers $FiltreGroupe existe deja" }

if (-not (Get-FsrmFileScreen | Where-Object Path -eq $Racine)) {
    $action = New-FsrmAction -Type Event -EventType Warning `
        -Body "Filtrage AsrCorp : [Source Io Owner] a tente d'enregistrer [Source File Path] (fichier audio/video interdit)."
    New-FsrmFileScreen -Path $Racine -IncludeGroup $FiltreGroupe -Active -Notification $action | Out-Null
    Write-Host "Filtre de fichiers actif sur $Racine" -ForegroundColor Green
} else { Write-Host "Filtre de fichiers deja present sur $Racine" }

# ---------------- 5. Recapitulatif ----------------
$tousDossiers = @($Racine) + ($Partages.Keys | Where-Object { $_ -ne 'Partages' } | ForEach-Object { "$Racine\$_" })

Write-Host "`n=== Recapitulatif : permissions NTFS ===" -ForegroundColor Cyan
$lignesAcl = foreach ($d in $tousDossiers) {
    foreach ($r in (Get-Acl $d).Access) {
        [pscustomobject]@{ Dossier = $d; Identite = $r.IdentityReference; Droits = $r.FileSystemRights
                           Herite = $r.IsInherited }
    }
}
$lignesAcl | Format-Table -AutoSize -Wrap

Write-Host "=== Recapitulatif : partages ===" -ForegroundColor Cyan
Get-SmbShare -Name @($Partages.Keys) | Format-Table Name, Path, FolderEnumerationMode -AutoSize

Write-Host "=== Recapitulatif : FSRM ===" -ForegroundColor Cyan
Get-FsrmAutoQuota | Format-Table Path, Template -AutoSize
Get-FsrmQuotaTemplate | Where-Object Name -eq $QuotaModele |
    Format-Table Name, @{ n = 'Taille (Mo)'; e = { $_.Size / 1MB } }, SoftLimit,
                 @{ n = 'Seuil (%)'; e = { $_.Threshold.Percentage } } -AutoSize
Get-FsrmFileScreen | Format-Table Path, Active, IncludeGroup -AutoSize
Get-FsrmFileGroup | Where-Object Name -eq $FiltreGroupe | Format-Table Name, IncludePattern -AutoSize

# ---------------- Controles ----------------
Write-Host "=== Controles ===" -ForegroundColor Cyan
$autorises = @($SidSysteme, $SidAdminsDom, $SidAuth, $SidCreateur |
               ForEach-Object { $_.Translate([System.Security.Principal.NTAccount]).Value })
Test-Etape "5 dossiers presents sous $Racine" {
    -not ($tousDossiers | Where-Object { -not (Test-Path $_) }) }
Test-Etape "Heritage desactive sur les 6 dossiers" {
    -not ($tousDossiers | Where-Object { -not (Get-Acl $_).AreAccessRulesProtected }) }
Test-Etape "ACL : uniquement des groupes DL_* et des identites systeme (aucun utilisateur, aucun GG_*)" {
    -not ($tousDossiers | ForEach-Object { (Get-Acl $_).Access } | Where-Object {
        $id = $_.IdentityReference.Value
        ($autorises -notcontains $id) -and ($id -notlike "$NetBIOS\DL_*") }) }
Test-Etape "6 partages SMB avec ABE (AccessBased)" {
    @(Get-SmbShare -Name @($Partages.Keys) | Where-Object { "$($_.FolderEnumerationMode)" -eq 'AccessBased' }).Count -eq 6 }
Test-Etape "Quota automatique strict de 500 Mo sur $Racine\Perso" {
    $m = Get-FsrmQuotaTemplate | Where-Object Name -eq $QuotaModele
    $m.Size -eq $QuotaTaille -and -not $m.SoftLimit -and
    [bool](Get-FsrmAutoQuota | Where-Object { $_.Path -eq "$Racine\Perso" -and $_.Template -eq $QuotaModele }) }
Test-Etape "Filtre actif .mp3/.mp4/.avi sur $Racine" {
    [bool](Get-FsrmFileScreen | Where-Object { $_.Path -eq $Racine -and $_.Active -and $_.IncludeGroup -contains $FiltreGroupe }) }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran, puis prendre l'instantane 'Serveur_fichiers'." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\06_serveur_fichiers.log avant de continuer." -ForegroundColor Red
}
