<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 1 : preparation du socle DC01 (Windows Server 2022).

.DESCRIPTION
    A executer UNE fois sur la VM fraichement installee, dans PowerShell lance "en tant qu'administrateur".
    Le script :
      1. deplace le lecteur CD/DVD sur R: pour liberer D: et E:
      2. initialise et formate les deux disques supplementaires en D: (Partages) et E: (Sauvegardes)
      3. fixe l'adresse IP statique 192.168.20.10/24, passerelle 192.168.20.1, DNS 127.0.0.1
      4. regle le fuseau horaire
      5. active le Bureau a distance (RDP) et ouvre le pare-feu correspondant
      6. renomme le serveur en DC01 puis redemarre
    Toutes les actions sont journalisees dans C:\Logs\01_preparation_DC01.log (a mettre en annexe du rapport).

.NOTES
    Apres le redemarrage : verifier avec  hostname ; ipconfig /all ; Get-Volume
    puis prendre l'instantane VirtualBox "Serveur_pret".
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

# ---------------- Parametres (cahier des charges, section 3.2) ----------------
$NomServeur   = 'DC01'
$AdresseIP    = '192.168.20.10'
$Prefixe      = 24
$Passerelle   = '192.168.20.1'
$DNS          = '127.0.0.1'                        # DC01 se resout lui-meme (futur DNS AD)
$FuseauHoraire = 'W. Central Africa Standard Time' # UTC+01:00 ; liste : Get-TimeZone -ListAvailable

New-Item -ItemType Directory -Path C:\Logs -Force | Out-Null
Start-Transcript -Path C:\Logs\01_preparation_DC01.log -Append

# ---------------- 1. Lecteur CD/DVD -> R: ----------------
# VirtualBox donne souvent D: au lecteur optique ; on le deplace pour reserver D: et E: aux donnees.
$cd = Get-CimInstance Win32_Volume -Filter 'DriveType=5' | Select-Object -First 1
if ($cd -and $cd.DriveLetter -ne 'R:') {
    Set-CimInstance -InputObject $cd -Property @{ DriveLetter = 'R:' }
    Write-Host "Lecteur optique deplace sur R:" -ForegroundColor Green
}

# ---------------- 2. Disques supplementaires -> D: et E: ----------------
$disquesVierges = Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Sort-Object Number
$cibles = @(
    @{ Lettre = 'D'; Nom = 'Partages' },
    @{ Lettre = 'E'; Nom = 'Sauvegardes' }
)
for ($i = 0; $i -lt [Math]::Min($disquesVierges.Count, $cibles.Count); $i++) {
    $d = $disquesVierges[$i]; $c = $cibles[$i]
    Initialize-Disk -Number $d.Number -PartitionStyle GPT
    New-Partition -DiskNumber $d.Number -UseMaximumSize -DriveLetter $c.Lettre |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel $c.Nom -Confirm:$false | Out-Null
    Write-Host "Disque $($d.Number) formate en $($c.Lettre): ($($c.Nom))" -ForegroundColor Green
}
if ($disquesVierges.Count -lt 2) {
    Write-Warning "Moins de 2 disques vierges trouves : verifier les disques ajoutes dans VirtualBox (Configuration > Stockage)."
}

# ---------------- 3. Adresse IP statique ----------------
# On prend la carte reseau active (nom 'Ethernet' en general, mais on ne le suppose pas).
$carte = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
if (-not $carte) { throw "Aucune carte reseau active : verifier que la VM est branchee sur le reseau interne 'lan-ad'." }

Set-NetIPInterface -InterfaceIndex $carte.ifIndex -Dhcp Disabled
Get-NetIPAddress -InterfaceIndex $carte.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Remove-NetIPAddress -Confirm:$false
Get-NetRoute -InterfaceIndex $carte.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Remove-NetRoute -Confirm:$false

New-NetIPAddress -InterfaceIndex $carte.ifIndex -IPAddress $AdresseIP -PrefixLength $Prefixe `
                 -DefaultGateway $Passerelle | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $carte.ifIndex -ServerAddresses $DNS
Write-Host "IP $AdresseIP/$Prefixe, passerelle $Passerelle, DNS $DNS sur '$($carte.Name)'" -ForegroundColor Green

# ---------------- 4. Fuseau horaire ----------------
Set-TimeZone -Id $FuseauHoraire
Write-Host "Fuseau horaire : $((Get-TimeZone).DisplayName)" -ForegroundColor Green

# ---------------- 5. Bureau a distance (RDP) ----------------
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
# Groupe de regles identifie par sa ressource : fonctionne en Windows francais comme anglais.
Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28752'
Write-Host "Bureau a distance active" -ForegroundColor Green

# ---------------- 6. Nom du serveur + redemarrage ----------------
Stop-Transcript
if ($env:COMPUTERNAME -ne $NomServeur) {
    Write-Host "Renommage en $NomServeur et redemarrage dans 10 secondes..." -ForegroundColor Yellow
    Rename-Computer -NewName $NomServeur -Force
    Start-Sleep -Seconds 10
    Restart-Computer -Force
} else {
    Write-Host "Le serveur s'appelle deja $NomServeur : aucun redemarrage necessaire." -ForegroundColor Green
}
