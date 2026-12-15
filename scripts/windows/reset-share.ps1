#Requires -RunAsAdministrator
# Remise en état du PC Windows en fin de TP.
$ErrorActionPreference = "SilentlyContinue"
Get-SmbSession | Close-SmbSession -Force
Remove-SmbShare -Name "Direction" -Force
Remove-Item -Path "C:\Partages\Direction" -Recurse -Force
Remove-LocalGroupMember -Group "Direction" -Member "dg"
Remove-LocalUser -Name "dg"
Remove-LocalGroup -Name "Direction"
Get-DnsClientNrptRule | Where-Object { $_.Namespace -eq ".glsi.lan" } | Remove-DnsClientNrptRule -Force
net use * /delete /y | Out-Null
Clear-DnsClientCache
Write-Host "[OK] Poste Windows remis en état (partage, utilisateur, groupe, règle NRPT)." -ForegroundColor Yellow
