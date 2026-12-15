#Requires -RunAsAdministrator
# Crée le partage Windows "Direction" (SMB3, chiffré). Le mot de passe est saisi, jamais écrit dans le script.
param(
    [string]$SharePath = "C:\Partages\Direction",
    [string]$ShareName = "Direction",
    [string]$GroupName = "Direction",
    [string]$UserName  = "dg",
    [SecureString]$Password
)
$ErrorActionPreference = "Stop"
if (-not $Password) { $Password = Read-Host "Mot de passe pour $UserName" -AsSecureString }

# Interface Host-Only en profil Privé + règle pare-feu SMB entrant
Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -like "192.168.56.*" } |
    ForEach-Object { Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private -ErrorAction SilentlyContinue }
Get-NetFirewallRule -Name "FPS-SMB-In-TCP" -ErrorAction SilentlyContinue | Enable-NetFirewallRule

# SMBv1 désactivé
Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force

# Groupe et utilisateur locaux
if (-not (Get-LocalGroup -Name $GroupName -ErrorAction SilentlyContinue)) {
    New-LocalGroup -Name $GroupName -Description "Groupe Direction SMARTTECH" | Out-Null
}
if (-not (Get-LocalUser -Name $UserName -ErrorAction SilentlyContinue)) {
    New-LocalUser -Name $UserName -Password $Password -PasswordNeverExpires | Out-Null
}
Add-LocalGroupMember -Group $GroupName -Member $UserName -ErrorAction SilentlyContinue

# Dossier + droits NTFS (SID : indépendant de la langue de Windows)
New-Item -ItemType Directory -Path $SharePath -Force | Out-Null
$admins = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
$system = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-18")
$group  = (Get-LocalGroup -Name $GroupName).SID
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
foreach ($pair in @(@($admins, "FullControl"), @($system, "FullControl"), @($group, "Modify"))) {
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($pair[0], $pair[1], "ContainerInherit,ObjectInherit", "None", "Allow")
    $acl.AddAccessRule($rule)
}
Set-Acl -Path $SharePath -AclObject $acl

# Partage chiffré, accessible uniquement au groupe Direction
if (Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue) { Remove-SmbShare -Name $ShareName -Force }
New-SmbShare -Name $ShareName -Path $SharePath -FullAccess $GroupName -EncryptData $true | Out-Null

Get-SmbShare -Name $ShareName
Write-Host "[OK] Partage Windows $ShareName configuré." -ForegroundColor Green
