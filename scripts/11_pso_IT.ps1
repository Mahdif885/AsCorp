<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 6 (partie D) : strategie de mot de passe affinee (PSO) pour le service Informatique.

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur".
    Une PSO (Password Settings Object) remplace la strategie du domaine (GPO 1 : 10 caracteres) pour
    les seuls membres d'un groupe. Ici : GG_IT, dont les comptes ont des droits plus sensibles.
      1. cree la PSO "PSO_IT_14car" : 14 caracteres, complexite, historique 10, verrouillage a 3 echecs
      2. l'applique au groupe global GG_IT
      3. verifie la strategie effective d'un membre IT (k.benali) et d'un non-membre (c.dubois)
      4. prouve l'effet : un mot de passe de 12 caracteres est refuse pour k.benali
    Le script peut etre relance sans risque.
    Journal : C:\Logs\11_pso_IT.log

.NOTES
    La PSO s'applique au prochain changement de mot de passe : les mots de passe actuels restent valides.
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory
$ErrorActionPreference = 'Stop'

$NomPSO     = 'PSO_IT_14car'
$Groupe     = 'GG_IT'
$MembreTest = 'k.benali'     # membre de GG_IT
$AutreTest  = 'c.dubois'     # hors GG_IT : reste sous la strategie du domaine
$MdpCourt   = 'Reseau@2026!' # 12 caracteres, complexe : accepte par le domaine (10), refuse par la PSO (14)

Start-Transcript -Path C:\Logs\11_pso_IT.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# ---------------- 1. Creation de la PSO ----------------
Write-Host "`n=== 1. Strategie de mot de passe affinee $NomPSO ===" -ForegroundColor Cyan
if (Get-ADFineGrainedPasswordPolicy -Filter "Name -eq '$NomPSO'") {
    Write-Host "$NomPSO existe deja"
} else {
    New-ADFineGrainedPasswordPolicy -Name $NomPSO `
        -Description 'Comptes du service Informatique : 14 caracteres minimum, verrouillage a 3 echecs' `
        -Precedence 10 `
        -MinPasswordLength 14 `
        -ComplexityEnabled $true `
        -PasswordHistoryCount 10 `
        -MinPasswordAge '1.00:00:00' `
        -MaxPasswordAge '90.00:00:00' `
        -LockoutThreshold 3 `
        -LockoutDuration '00:30:00' `
        -LockoutObservationWindow '00:30:00' `
        -ReversibleEncryptionEnabled $false `
        -ProtectedFromAccidentalDeletion $true
    Write-Host "$NomPSO creee" -ForegroundColor Green
}

# ---------------- 2. Application au groupe GG_IT ----------------
Write-Host "`n=== 2. Application au groupe $Groupe ===" -ForegroundColor Cyan
$sujets = (Get-ADFineGrainedPasswordPolicySubject -Identity $NomPSO).Name
if ($sujets -contains $Groupe) {
    Write-Host "$NomPSO deja appliquee a $Groupe"
} else {
    Add-ADFineGrainedPasswordPolicySubject -Identity $NomPSO -Subjects $Groupe
    Write-Host "$NomPSO appliquee a $Groupe" -ForegroundColor Green
}

# ---------------- 3. Recapitulatif ----------------
Write-Host "`n=== Recapitulatif : PSO ===" -ForegroundColor Cyan
Get-ADFineGrainedPasswordPolicy -Identity $NomPSO |
    Format-List Name, Precedence, MinPasswordLength, ComplexityEnabled, PasswordHistoryCount,
                MaxPasswordAge, LockoutThreshold, LockoutDuration, AppliesTo

Write-Host "=== Strategie effective par utilisateur ===" -ForegroundColor Cyan
foreach ($u in $MembreTest, $AutreTest) {
    $pso = Get-ADUserResultantPasswordPolicy -Identity $u
    if ($pso) { Write-Host ("{0,-10} : {1} ({2} caracteres)" -f $u, $pso.Name, $pso.MinPasswordLength) }
    else      { Write-Host ("{0,-10} : strategie du domaine ({1} caracteres)" -f $u, (Get-ADDefaultDomainPasswordPolicy).MinPasswordLength) }
}

# ---------------- 4. Preuve par l'essai ----------------
Write-Host "`n=== Essai : mot de passe de 12 caracteres pour $MembreTest ===" -ForegroundColor Cyan
$refuse = $false
try {
    Set-ADAccountPassword -Identity $MembreTest -Reset -NewPassword (ConvertTo-SecureString $MdpCourt -AsPlainText -Force)
    Write-Host "Mot de passe ACCEPTE (inattendu) : redefinir le mot de passe de $MembreTest ensuite." -ForegroundColor Red
} catch {
    $refuse = $true
    Write-Host "Refuse comme attendu : $($_.Exception.Message)" -ForegroundColor Green
}

# ---------------- Controles ----------------
Write-Host "`n=== Controles ===" -ForegroundColor Cyan
Test-Etape "PSO de 14 caracteres avec verrouillage a 3 echecs" {
    $p = Get-ADFineGrainedPasswordPolicy -Identity $NomPSO
    $p.MinPasswordLength -eq 14 -and $p.ComplexityEnabled -and $p.LockoutThreshold -eq 3 }
Test-Etape "PSO appliquee a $Groupe (groupe, jamais un utilisateur nominatif)" {
    (Get-ADFineGrainedPasswordPolicySubject -Identity $NomPSO).Name -contains $Groupe }
Test-Etape "$MembreTest (IT) soumis a $NomPSO" { (Get-ADUserResultantPasswordPolicy -Identity $MembreTest).Name -eq $NomPSO }
Test-Etape "$AutreTest (Comptabilite) reste sous la strategie du domaine" { -not (Get-ADUserResultantPasswordPolicy -Identity $AutreTest) }
Test-Etape "Mot de passe de 12 caracteres refuse pour $MembreTest" { $refuse }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran (securite, section 6 du rapport)." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\11_pso_IT.log." -ForegroundColor Red
}
