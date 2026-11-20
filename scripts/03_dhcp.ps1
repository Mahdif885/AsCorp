<#
.SYNOPSIS
    Projet 2 - AsrCorp - Phase 3 : serveur DHCP d'entreprise autorise dans Active Directory.

.DESCRIPTION
    A executer sur DC01 (connecte en ASRCORP\Administrator), PowerShell "en tant qu'administrateur".
      1. installe le role DHCP + console
      2. cree les groupes de securite DHCP et autorise le serveur dans AD
      3. cree l'etendue LAN-AD 192.168.20.100-200 et exclut 192.168.20.1-99
      4. configure les options 003 (routeur), 006 (DNS), 015 (domaine)
      5. active la mise a jour DNS dynamique des clients
      6. affiche un recapitulatif a capturer
    Le script peut etre relance sans risque : il ne recree pas ce qui existe deja.
    Journal : C:\Logs\03_dhcp.log
#>

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$FQDN        = 'DC01.asrcorp.local'
$IPServeur   = '192.168.20.10'
$NomEtendue  = 'LAN-AD'
$ScopeId     = '192.168.20.0'
$Debut       = '192.168.20.100'
$Fin         = '192.168.20.200'
$Masque      = '255.255.255.0'
$ExclDebut   = '192.168.20.1'
$ExclFin     = '192.168.20.99'
$Routeur     = '192.168.20.1'
$ServeurDNS  = '192.168.20.10'
$DomaineDNS  = 'asrcorp.local'
$DureeBail   = New-TimeSpan -Days 8

Start-Transcript -Path C:\Logs\03_dhcp.log -Append

# ---------------- 1. Role DHCP ----------------
$res = Install-WindowsFeature DHCP -IncludeManagementTools
Write-Host "Installation du role DHCP : $($res.ExitCode)" -ForegroundColor Green

# ---------------- 2. Groupes de securite + autorisation AD ----------------
# Groupes locaux "DHCP Administrators" / "DHCP Users" (etape de l'assistant post-installation)
netsh dhcp add securitygroups | Out-Null
Restart-Service DHCPServer

if (-not (Get-DhcpServerInDC | Where-Object IPAddress -eq $IPServeur)) {
    Add-DhcpServerInDC -DnsName $FQDN -IPAddress $IPServeur
    Write-Host "Serveur DHCP $FQDN autorise dans Active Directory" -ForegroundColor Green
}
# Indique au Gestionnaire de serveur que la configuration post-installation est terminee
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12' -Name ConfigurationState -Value 2

# ---------------- 3. Etendue + exclusion ----------------
if (-not (Get-DhcpServerv4Scope -ScopeId $ScopeId -ErrorAction SilentlyContinue)) {
    Add-DhcpServerv4Scope -Name $NomEtendue -StartRange $Debut -EndRange $Fin -SubnetMask $Masque `
                          -LeaseDuration $DureeBail -State Active
    Write-Host "Etendue $NomEtendue creee ($Debut - $Fin)" -ForegroundColor Green
}
if (-not (Get-DhcpServerv4ExclusionRange -ScopeId $ScopeId -ErrorAction SilentlyContinue)) {
    # La plage 1-99 deborde l'etendue (100-200) : on l'ajoute au niveau de l'etendue pour respecter
    # le cahier des charges ; en pratique elle protege les adresses fixes si l'etendue est elargie.
    try {
        Add-DhcpServerv4ExclusionRange -ScopeId $ScopeId -StartRange $ExclDebut -EndRange $ExclFin
        Write-Host "Exclusion $ExclDebut - $ExclFin ajoutee" -ForegroundColor Green
    } catch {
        Write-Warning "Exclusion refusee (hors etendue) : $($_.Exception.Message)"
        Write-Warning "Les adresses 1-99 sont de toute facon hors de la plage distribuee (100-200)."
    }
}

# ---------------- 4. Options 003 / 006 / 015 ----------------
Set-DhcpServerv4OptionValue -ScopeId $ScopeId -Router $Routeur -DnsServer $ServeurDNS -DnsDomain $DomaineDNS
Write-Host "Options : 003 routeur $Routeur, 006 DNS $ServeurDNS, 015 domaine $DomaineDNS" -ForegroundColor Green

# ---------------- 5. Mise a jour DNS dynamique ----------------
Set-DhcpServerv4DnsSetting -DynamicUpdates Always -DeleteDnsRROnLeaseExpiry $true

# ---------------- 6. Recapitulatif ----------------
Write-Host "`n=== Serveurs DHCP autorises dans AD ===" -ForegroundColor Cyan
Get-DhcpServerInDC | Format-Table DnsName, IPAddress -AutoSize
Write-Host "=== Etendue ===" -ForegroundColor Cyan
Get-DhcpServerv4Scope | Format-Table ScopeId, Name, StartRange, EndRange, SubnetMask, State, LeaseDuration -AutoSize
Write-Host "=== Exclusions ===" -ForegroundColor Cyan
Get-DhcpServerv4ExclusionRange -ScopeId $ScopeId -ErrorAction SilentlyContinue | Format-Table -AutoSize
Write-Host "=== Options de l'etendue ===" -ForegroundColor Cyan
Get-DhcpServerv4OptionValue -ScopeId $ScopeId | Format-Table OptionId, Name, Value -AutoSize

Stop-Transcript
Write-Host "Capturer cet ecran, puis prendre l'instantane 'DHCP_Operationnel'." -ForegroundColor Yellow
