<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 2 (partie A) : installation du role AD DS et creation de la foret asrcorp.local.

.DESCRIPTION
    A executer sur DC01 (apres la Phase 1), dans PowerShell "en tant qu'administrateur".
      1. verifie les prerequis (nom DC01, IP statique, DNS 127.0.0.1)
      2. installe le role AD DS + les outils d'administration (RSAT)
      3. promeut DC01 en premier controleur de la foret racine asrcorp.local (NetBIOS ASRCORP),
         avec le DNS integre a Active Directory
    Le serveur REDEMARRE automatiquement a la fin. Se reconnecter ensuite avec ASRCORP\Administrator
    (meme mot de passe qu'avant) puis lancer 02b_verification_DNS.ps1.
    Journal : C:\Logs\02a_installation_ADDS.log
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$Domaine  = 'asrcorp.local'
$NetBIOS  = 'ASRCORP'
$IPServeur = '192.168.20.10'

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\02a_installation_ADDS.log -Append

# ---------------- 1. Prerequis ----------------
if ($env:COMPUTERNAME -ne 'DC01') { throw "Le serveur doit s'appeler DC01 (Phase 1 non terminee)." }
$ip = Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -eq $IPServeur
if (-not $ip) { throw "L'adresse $IPServeur n'est pas configuree (Phase 1 non terminee)." }
if ($ip.PrefixOrigin -ne 'Manual') { throw "L'adresse $IPServeur doit etre statique, pas DHCP." }
$dns = (Get-DnsClientServerAddress -InterfaceIndex $ip.InterfaceIndex -AddressFamily IPv4).ServerAddresses
if ($dns -notcontains '127.0.0.1') { Write-Warning "Le DNS de la carte n'est pas 127.0.0.1 (actuel : $dns)." }
Write-Host "Prerequis OK : DC01, $IPServeur statique, DNS $dns" -ForegroundColor Green

# ---------------- 2. Role AD DS ----------------
$res = Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
Write-Host "Installation AD DS : $($res.ExitCode)" -ForegroundColor Green

# ---------------- 3. Creation de la foret ----------------
Import-Module ADDSDeployment
Write-Host ""
Write-Host "Mot de passe DSRM (mode de restauration des services d'annuaire)." -ForegroundColor Yellow
Write-Host "10 caracteres minimum, majuscule + minuscule + chiffre + symbole. A noter dans le fichier d'identifiants." -ForegroundColor Yellow
$dsrm = Read-Host -AsSecureString "Mot de passe DSRM"

Stop-Transcript   # le serveur redemarre a la fin de la commande suivante

Install-ADDSForest `
    -DomainName $Domaine `
    -DomainNetbiosName $NetBIOS `
    -ForestMode WinThreshold `
    -DomainMode WinThreshold `
    -InstallDns:$true `
    -DatabasePath 'C:\Windows\NTDS' `
    -LogPath 'C:\Windows\NTDS' `
    -SysvolPath 'C:\Windows\SYSVOL' `
    -SafeModeAdministratorPassword $dsrm `
    -NoRebootOnCompletion:$false `
    -Force
