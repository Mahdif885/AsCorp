<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 4 (partie A) : structure de l'annuaire (OU, groupes AGDLP, rangement de CLIENT01).

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur".
    A lancer AVANT l'import des utilisateurs (le CSV reference ces OU et ces groupes).
      1. cree les 7 unites d'organisation (OU) a la racine du domaine
      2. cree les 4 groupes globaux metier GG_* dans OU=Groupes            (le "G" de AGDLP)
      3. cree les 6 groupes de domaine local DL_Partage_* dans OU=Groupes  (le "DL" de AGDLP)
      4. imbrique les GG_* dans les DL_* (qui a acces a quel partage)
      5. deplace le poste CLIENT01 de CN=Computers vers OU=Ordinateurs
      6. affiche un recapitulatif a capturer
    Le script peut etre relance sans risque : il ne recree pas ce qui existe deja.
    Journal : C:\Logs\04_structure.log

.NOTES
    DC01 reste volontairement dans l'OU "Domain Controllers" : le deplacer lui ferait perdre la
    "Default Domain Controllers Policy". OU=Serveurs accueillera les futurs serveurs membres.
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC01') {
    throw "Ce script doit etre lance sur DC01 (machine actuelle : $env:COMPUTERNAME)."
}

$DN       = (Get-ADDomain).DistinguishedName        # DC=asrcorp,DC=local
$OUGroupes = "OU=Groupes,$DN"

# ---------------- Parametres (cahier des charges, section 3.4) ----------------
$OUs = [ordered]@{
    'Direction'           = 'Comptes des directeurs et cadres dirigeants'
    'Informatique'        = 'Comptes des administrateurs systeme et techniciens support'
    'Comptabilite'        = 'Collaborateurs financiers et gestionnaires de paie'
    'Ressources_Humaines' = 'Personnel de gestion du personnel et du recrutement'
    'Ordinateurs'         = 'Postes de travail membres du domaine'
    'Groupes'             = 'Groupes de securite (GG_*) et de ressources (DL_*)'
    'Serveurs'            = 'Serveurs membres'
}

# Groupes globaux : un par metier, ils contiennent les UTILISATEURS.
$GG = [ordered]@{
    'GG_Direction' = 'Groupe global - membres de la Direction'
    'GG_IT'        = 'Groupe global - membres du service Informatique'
    'GG_Compta'    = 'Groupe global - membres de la Comptabilite'
    'GG_RH'        = 'Groupe global - membres des Ressources Humaines'
}

# Groupes de domaine local : un par (partage, niveau d'acces). Ce sont EUX qui recevront les
# permissions NTFS (Phase 5). La valeur = liste des GG_* a imbriquer dedans.
$DL = [ordered]@{
    'DL_Partage_Commun_R'     = 'GG_Direction', 'GG_IT', 'GG_Compta', 'GG_RH'   # tout le monde lit Commun
    'DL_Partage_Commun_RW'    = 'GG_Direction', 'GG_IT'                         # seuls Direction et IT y ecrivent
    'DL_Partage_Direction_RW' = 'GG_Direction'
    'DL_Partage_Compta_RW'    = 'GG_Compta'
    'DL_Partage_RH_RW'        = 'GG_RH'
    'DL_Partage_Perso_RW'     = 'GG_Direction', 'GG_IT', 'GG_Compta', 'GG_RH'   # chacun cree son dossier personnel
}

Start-Transcript -Path C:\Logs\04_structure.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# ---------------- 1. Unites d'organisation ----------------
Write-Host "`n=== 1. Unites d'organisation ===" -ForegroundColor Cyan
foreach ($nom in $OUs.Keys) {
    if (Get-ADOrganizationalUnit -Filter "Name -eq '$nom'" -SearchBase $DN -SearchScope OneLevel) {
        Write-Host "OU=$nom existe deja"
    } else {
        # Protection contre la suppression accidentelle : il faudra la decocher pour supprimer l'OU.
        New-ADOrganizationalUnit -Name $nom -Path $DN -Description $OUs[$nom] -ProtectedFromAccidentalDeletion $true
        Write-Host "OU=$nom creee" -ForegroundColor Green
    }
}

# ---------------- 2. Groupes globaux GG_* ----------------
Write-Host "`n=== 2. Groupes globaux (metiers) ===" -ForegroundColor Cyan
foreach ($nom in $GG.Keys) {
    if (Get-ADGroup -Filter "SamAccountName -eq '$nom'") {
        Write-Host "$nom existe deja"
    } else {
        New-ADGroup -Name $nom -SamAccountName $nom -GroupScope Global -GroupCategory Security `
                    -Path $OUGroupes -Description $GG[$nom]
        Write-Host "$nom cree (Global, Securite)" -ForegroundColor Green
    }
}

# ---------------- 3. Groupes de domaine local DL_* ----------------
Write-Host "`n=== 3. Groupes de domaine local (ressources) ===" -ForegroundColor Cyan
foreach ($nom in $DL.Keys) {
    if (Get-ADGroup -Filter "SamAccountName -eq '$nom'") {
        Write-Host "$nom existe deja"
    } else {
        $acces = if ($nom -like '*_RW') { 'lecture/ecriture' } else { 'lecture seule' }
        New-ADGroup -Name $nom -SamAccountName $nom -GroupScope DomainLocal -GroupCategory Security `
                    -Path $OUGroupes -Description "Groupe de domaine local - acces $acces au partage"
        Write-Host "$nom cree (DomainLocal, Securite)" -ForegroundColor Green
    }
}

# ---------------- 4. Imbrication GG_* -> DL_* ----------------
Write-Host "`n=== 4. Imbrication des groupes globaux dans les groupes de domaine local ===" -ForegroundColor Cyan
foreach ($nomDL in $DL.Keys) {
    $dejaMembres = (Get-ADGroupMember -Identity $nomDL).SamAccountName
    foreach ($nomGG in $DL[$nomDL]) {
        if ($dejaMembres -contains $nomGG) {
            Write-Host "$nomGG est deja membre de $nomDL"
        } else {
            Add-ADGroupMember -Identity $nomDL -Members $nomGG
            Write-Host "$nomGG -> $nomDL" -ForegroundColor Green
        }
    }
}

# ---------------- 5. CLIENT01 -> OU=Ordinateurs ----------------
Write-Host "`n=== 5. Rangement du poste CLIENT01 ===" -ForegroundColor Cyan
$poste = Get-ADComputer -Filter "Name -eq 'CLIENT01'"
if (-not $poste) {
    Write-Warning "CLIENT01 introuvable dans l'annuaire : joindre le poste au domaine puis relancer ce script."
} elseif ($poste.DistinguishedName -like "*,OU=Ordinateurs,$DN") {
    Write-Host "CLIENT01 est deja dans OU=Ordinateurs"
} else {
    Move-ADObject -Identity $poste.DistinguishedName -TargetPath "OU=Ordinateurs,$DN"
    Write-Host "CLIENT01 deplace de CN=Computers vers OU=Ordinateurs" -ForegroundColor Green
}

# ---------------- 6. Recapitulatif et controles ----------------
Write-Host "`n=== Recapitulatif : OU ===" -ForegroundColor Cyan
Get-ADOrganizationalUnit -Filter * -SearchBase $DN -SearchScope OneLevel -Properties Description |
    Sort-Object Name | Format-Table Name, Description -AutoSize

Write-Host "=== Recapitulatif : groupes de OU=Groupes ===" -ForegroundColor Cyan
Get-ADGroup -Filter * -SearchBase $OUGroupes | Sort-Object GroupScope, Name |
    Format-Table Name, GroupScope, GroupCategory -AutoSize

Write-Host "=== Recapitulatif : AGDLP (qui est dans quel DL) ===" -ForegroundColor Cyan
foreach ($nomDL in $DL.Keys) {
    $membres = (Get-ADGroupMember -Identity $nomDL).SamAccountName | Sort-Object
    Write-Host ("{0,-26} <- {1}" -f $nomDL, ($membres -join ', '))
}

Write-Host "`n=== Controles ===" -ForegroundColor Cyan
Test-Etape "7 OU presentes a la racine du domaine" {
    $presentes = (Get-ADOrganizationalUnit -Filter * -SearchBase $DN -SearchScope OneLevel).Name
    -not ($OUs.Keys | Where-Object { $presentes -notcontains $_ }) }
Test-Etape "4 groupes globaux GG_* dans OU=Groupes" {
    @(Get-ADGroup -Filter "Name -like 'GG_*'" -SearchBase $OUGroupes | Where-Object GroupScope -eq 'Global').Count -eq 4 }
Test-Etape "6 groupes de domaine local DL_* dans OU=Groupes" {
    @(Get-ADGroup -Filter "Name -like 'DL_*'" -SearchBase $OUGroupes | Where-Object GroupScope -eq 'DomainLocal').Count -eq 6 }
Test-Etape "Aucun utilisateur directement dans un DL_* (regle AGDLP)" {
    -not ($DL.Keys | ForEach-Object { Get-ADGroupMember -Identity $_ } | Where-Object objectClass -eq 'user') }
Test-Etape "CLIENT01 dans OU=Ordinateurs" {
    (Get-ADComputer CLIENT01).DistinguishedName -eq "CN=CLIENT01,OU=Ordinateurs,$DN" }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran, puis prendre l'instantane 'Structure_AD'." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\04_structure.log avant de continuer." -ForegroundColor Red
}
