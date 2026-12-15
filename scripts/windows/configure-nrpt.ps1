#Requires -RunAsAdministrator
# Règle NRPT : seules les requêtes *.glsi.lan sont envoyées au DNS de srv.
param(
    [string]$Namespace = ".glsi.lan",
    [string]$DnsServer = "192.168.56.10"
)
$ErrorActionPreference = "Stop"

# idempotent : supprime les règles existantes pour ce namespace (évite les doublons)
Get-DnsClientNrptRule | Where-Object { $_.Namespace -eq $Namespace } | Remove-DnsClientNrptRule -Force
Add-DnsClientNrptRule -Namespace $Namespace -NameServers $DnsServer
Clear-DnsClientCache

Get-DnsClientNrptRule | Where-Object { $_.Namespace -eq $Namespace } | Format-List Name, Namespace, NameServers
# nslookup ignore la NRPT : on teste avec Resolve-DnsName
Resolve-DnsName srv.glsi.lan
Resolve-DnsName bureau.glsi.lan
