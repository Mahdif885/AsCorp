<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 6 (partie E) : sauvegarde de l'etat du systeme de DC01 et tache quotidienne.

.DESCRIPTION
    A executer sur DC01, connecte en ASRCORP\Administrator, dans PowerShell "en tant qu'administrateur".
    L'etat du systeme (System State) d'un controleur de domaine contient la base Active Directory (NTDS),
    SYSVOL (GPO), le registre, les fichiers de demarrage et la base de certificats : c'est ce qu'il faut
    pour reconstruire le controleur apres une panne.
      1. installe la fonctionnalite Windows-Server-Backup
      2. verifie le volume cible E: (Sauvegardes) et l'espace libre
      3. lance une sauvegarde complete de l'etat du systeme vers E: (10 a 30 minutes)
      4. cree la tache planifiee quotidienne "AsrCorp_Sauvegarde_EtatSysteme" (02h00, compte SYSTEM),
         qui ne garde que la derniere version avant d'en creer une nouvelle (E: = 20 Go)
      5. affiche les versions de sauvegarde disponibles et l'etat de la tache
    Journal : C:\Logs\12_sauvegarde.log
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

if ($env:COMPUTERNAME -ne 'DC01') { throw "Ce script doit etre lance sur DC01 (machine actuelle : $env:COMPUTERNAME)." }

$Cible     = 'E:'
$NomTache  = 'AsrCorp_Sauvegarde_EtatSysteme'
$Heure     = '02:00'
$Versions  = 1           # sauvegardes conservees avant chaque nouvelle (E: = 20 Go, une sauvegarde = ~9 Go)
$EspaceMin = 12GB        # un etat du systeme de controleur de domaine fait en general 8 a 12 Go

Start-Transcript -Path C:\Logs\12_sauvegarde.log -Append

$script:Echecs = 0
function Test-Etape($Libelle, [scriptblock]$Test) {
    try   { $ok = & $Test } catch { $ok = $false }
    if ($ok) { Write-Host "[OK] $Libelle" -ForegroundColor Green }
    else     { Write-Host "[KO] $Libelle" -ForegroundColor Red; $script:Echecs++ }
}

# ---------------- 1. Fonctionnalite ----------------
Write-Host "`n=== 1. Fonctionnalite Windows-Server-Backup ===" -ForegroundColor Cyan
$res = Install-WindowsFeature Windows-Server-Backup -IncludeManagementTools
Write-Host "Installation : $($res.ExitCode)" -ForegroundColor Green

# ---------------- 2. Volume cible ----------------
Write-Host "`n=== 2. Volume cible $Cible ===" -ForegroundColor Cyan
$vol = Get-Volume -DriveLetter $Cible.TrimEnd(':') -ErrorAction SilentlyContinue
if (-not $vol) { Stop-Transcript; throw "Volume $Cible introuvable (voir 01_preparation_DC01.ps1)." }
Write-Host ("{0} '{1}' : {2:N1} Go libres sur {3:N1} Go" -f $Cible, $vol.FileSystemLabel, ($vol.SizeRemaining / 1GB), ($vol.Size / 1GB))
if ($vol.SizeRemaining -lt $EspaceMin) {
    Write-Warning "Moins de $($EspaceMin / 1GB) Go libres : suppression des anciennes sauvegardes (garde la plus recente)."
    wbadmin delete systemstatebackup -backupTarget:$Cible -keepVersions:1 -quiet
}

# ---------------- 3. Sauvegarde immediate ----------------
Write-Host "`n=== 3. Sauvegarde de l'etat du systeme vers $Cible (10 a 30 minutes, ne pas fermer la fenetre) ===" -ForegroundColor Cyan
$debut = Get-Date
wbadmin start systemstatebackup -backupTarget:$Cible -quiet
$codeSauvegarde = $LASTEXITCODE
Write-Host ("Duree : {0:mm\:ss} - code de sortie : {1}" -f ((Get-Date) - $debut), $codeSauvegarde)

# ---------------- 4. Tache planifiee quotidienne ----------------
Write-Host "`n=== 4. Tache planifiee $NomTache (tous les jours a $Heure) ===" -ForegroundColor Cyan
$commande = "wbadmin delete systemstatebackup -backupTarget:$Cible -keepVersions:$Versions -quiet & " +
            "wbadmin start systemstatebackup -backupTarget:$Cible -quiet"
$action    = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c $commande"
$trigger   = New-ScheduledTaskTrigger -Daily -At $Heure
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
# StartWhenAvailable : si la VM est eteinte a 02h00, la sauvegarde se lance au demarrage suivant.
$reglages  = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
Register-ScheduledTask -TaskName $NomTache -Action $action -Trigger $trigger -Principal $principal `
    -Settings $reglages -Description "Sauvegarde quotidienne de l'etat du systeme de DC01 vers $Cible ($Versions versions conservees)" `
    -Force | Out-Null
Write-Host "Tache $NomTache enregistree" -ForegroundColor Green

# ---------------- 5. Recapitulatif ----------------
Write-Host "`n=== Versions de sauvegarde disponibles sur $Cible ===" -ForegroundColor Cyan
$versionsTexte = wbadmin get versions -backupTarget:$Cible
$versionsTexte

Write-Host "=== Tache planifiee ===" -ForegroundColor Cyan
Get-ScheduledTask -TaskName $NomTache | Get-ScheduledTaskInfo |
    Format-List TaskName, NextRunTime, LastRunTime, LastTaskResult

# ---------------- Controles ----------------
Write-Host "=== Controles ===" -ForegroundColor Cyan
Test-Etape "Fonctionnalite Windows-Server-Backup installee" { (Get-WindowsFeature Windows-Server-Backup).Installed }
Test-Etape "Sauvegarde de l'etat du systeme terminee sans erreur (code 0)" { $codeSauvegarde -eq 0 }
Test-Etape "Au moins une version de sauvegarde presente sur $Cible" {
    [bool]($versionsTexte | Select-String 'Version identifier|Identificateur de version') }
Test-Etape "Tache $NomTache planifiee chaque jour a $Heure sous SYSTEM" {
    $t = Get-ScheduledTask -TaskName $NomTache
    $t.Principal.UserId -eq 'SYSTEM' -and $t.Triggers[0].StartBoundary -like "*T$($Heure):00*" }

Stop-Transcript
if ($script:Echecs -eq 0) {
    Write-Host "`nTout est [OK] : capturer cet ecran (test n11, partie sauvegarde)." -ForegroundColor Yellow
} else {
    Write-Host "`n$($script:Echecs) controle(s) [KO] : envoyer C:\Logs\12_sauvegarde.log." -ForegroundColor Red
}
