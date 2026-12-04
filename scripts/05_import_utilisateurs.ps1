<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 4 (partie A) : import en masse des utilisateurs depuis utilisateurs.csv.

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur",
    APRES 04_structure.ps1 (les OU et les groupes GG_* doivent exister).
    Le fichier utilisateurs.csv doit etre dans le meme dossier que ce script
    (colonnes : Prenom;Nom;Login;OU;Groupe;MotDePasse - separateur point-virgule).
    Pour chaque ligne, le script :
      1. controle la ligne (colonnes remplies, OU et groupe existants, mot de passe >= 10 caracteres)
      2. cree le compte dans son OU, actif, avec changement de mot de passe impose a la 1re connexion
      3. ajoute le compte a son groupe global GG_* (jamais directement a un DL_* : regle AGDLP)
    Une ligne en erreur n'arrete pas l'import : elle est signalee [KO] et le script passe a la suivante.
    Le script peut etre relance sans risque : un compte deja present est ignore (son groupe est verifie).
    Les mots de passe ne sont jamais affiches ni ecrits dans le journal.
    Journal : C:\Logs\05_import_utilisateurs.log

.PARAMETER CsvPath
    Chemin du fichier CSV (par defaut : utilisateurs.csv a cote du script).
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory
param(
    [string]$CsvPath = (Join-Path $PSScriptRoot 'utilisateurs.csv')
)
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC01') {
    throw "Ce script doit etre lance sur DC01 (machine actuelle : $env:COMPUTERNAME)."
}
if (-not (Test-Path $CsvPath)) {
    throw "Fichier introuvable : $CsvPath (le placer dans le meme dossier que le script)."
}

$Domaine  = (Get-ADDomain).DNSRoot                 # asrcorp.local
$DN       = (Get-ADDomain).DistinguishedName       # DC=asrcorp,DC=local
$Colonnes = 'Prenom', 'Nom', 'Login', 'OU', 'Groupe', 'MotDePasse'

Start-Transcript -Path C:\Logs\05_import_utilisateurs.log -Append

$lignes = @(Import-Csv -Path $CsvPath -Delimiter ';')
Write-Host "`n=== Import de $($lignes.Count) ligne(s) depuis $CsvPath ===" -ForegroundColor Cyan

$crees = 0; $existants = 0; $erreurs = 0
$numero = 1                                        # la ligne 1 du fichier est l'en-tete

foreach ($l in $lignes) {
    $numero++
    $login = "$($l.Login)".Trim()
    try {
        # ---- 1. Controles de la ligne ----
        foreach ($c in $Colonnes) {
            if ([string]::IsNullOrWhiteSpace($l.$c)) { throw "colonne '$c' vide" }
        }
        if ($login.Length -gt 20) { throw "login de plus de 20 caracteres (limite sAMAccountName)" }
        if ($l.MotDePasse.Length -lt 10) { throw "mot de passe de moins de 10 caracteres (GPO n1)" }
        if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$($l.OU)'" -SearchBase $DN -SearchScope OneLevel)) {
            throw "OU '$($l.OU)' inexistante (lancer 04_structure.ps1 ou corriger le CSV)"
        }
        if (-not (Get-ADGroup -Filter "SamAccountName -eq '$($l.Groupe)'")) {
            throw "groupe '$($l.Groupe)' inexistant"
        }

        # ---- 2. Creation du compte (sauf s'il existe deja) ----
        if (Get-ADUser -Filter "SamAccountName -eq '$login'") {
            Write-Host "[--] $login existe deja : compte non modifie"
            $existants++
        } else {
            $nomComplet = "$($l.Prenom) $($l.Nom)"
            $mdp = ConvertTo-SecureString $l.MotDePasse -AsPlainText -Force
            New-ADUser -Name $nomComplet -DisplayName $nomComplet `
                       -GivenName $l.Prenom -Surname $l.Nom `
                       -SamAccountName $login -UserPrincipalName "$login@$Domaine" `
                       -Path "OU=$($l.OU),$DN" -Department $l.OU `
                       -AccountPassword $mdp -Enabled $true -ChangePasswordAtLogon $true
            Write-Host "[OK] $login cree dans OU=$($l.OU)" -ForegroundColor Green
            $crees++
        }

        # ---- 3. Appartenance au groupe global ----
        $membres = (Get-ADGroupMember -Identity $l.Groupe).SamAccountName
        if ($membres -notcontains $login) {
            Add-ADGroupMember -Identity $l.Groupe -Members $login
            Write-Host "     $login -> $($l.Groupe)" -ForegroundColor Green
        }
    } catch {
        Write-Host "[KO] ligne $numero ($login) : $($_.Exception.Message)" -ForegroundColor Red
        $erreurs++
    }
}

Write-Host "`nBilan : $crees cree(s), $existants deja present(s), $erreurs erreur(s)." -ForegroundColor Cyan

# ---------------- Recapitulatif ----------------
Write-Host "`n=== Recapitulatif : comptes par OU ===" -ForegroundColor Cyan
$logins = $lignes | ForEach-Object { "$($_.Login)".Trim() } | Where-Object { $_ }
$comptes = foreach ($login in $logins) {
    Get-ADUser -Filter "SamAccountName -eq '$login'" -Properties MemberOf, pwdLastSet
}
$comptes | Sort-Object DistinguishedName | Select-Object `
    @{ n = 'Nom';     e = { $_.Name } },
    @{ n = 'Login';   e = { $_.SamAccountName } },
    @{ n = 'OU';      e = { ($_.DistinguishedName -split ',')[1] -replace '^OU=' } },
    @{ n = 'Groupes'; e = { ($_.MemberOf | ForEach-Object { ($_ -split ',')[0] -replace '^CN=' }) -join ', ' } },
    @{ n = 'Actif';   e = { $_.Enabled } },
    @{ n = 'ChangerMdp'; e = { $_.pwdLastSet -eq 0 } } |
    Format-Table -AutoSize

# ---------------- Controles ----------------
Write-Host "=== Controles ===" -ForegroundColor Cyan
$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}
Test-Etape "Aucune ligne du CSV en erreur" { $erreurs -eq 0 }
Test-Etape "$($lignes.Count) comptes du CSV presents dans l'annuaire" { @($comptes).Count -eq $lignes.Count }
Test-Etape "Chaque compte est membre de son groupe GG_*" {
    -not ($lignes | Where-Object {
        (Get-ADGroupMember -Identity $_.Groupe).SamAccountName -notcontains "$($_.Login)".Trim() }) }
Test-Etape "Aucun utilisateur directement dans un DL_* (regle AGDLP)" {
    -not (Get-ADGroup -Filter "Name -like 'DL_*'" | ForEach-Object { Get-ADGroupMember -Identity $_ } |
          Where-Object objectClass -eq 'user') }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran (test n4 du tableau de recette)." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\05_import_utilisateurs.log avant de continuer." -ForegroundColor Red
}
