<div align="center">

<img src="images/logo_ucad.png" alt="Logo Université Cheikh Anta Diop de Dakar" width="145"/>

### UNIVERSITÉ CHEIKH ANTA DIOP DE DAKAR (UCAD)
#### ÉCOLE SUPÉRIEURE POLYTECHNIQUE (ESP)
**Département Génie Informatique (DGI)**
*Licence 3 Génie Logiciel et Systèmes d'Information (L3 GLSI-C) — Année universitaire 2026–2027*

---

# RAPPORT DE TP DE SYNTHÈSE
## Infrastructure PME SMARTTECH (`glsi.lan`) : DHCP, DNS, accès distants et partage de fichiers sécurisé
**Module : Services Réseaux Avancés**

**Réalisé par le binôme :**
**Mamadou DIA** — **Ehi Diamhen WINTER**

**Enseignant :** Dr GUEYE
**Date de rendu :** 16 décembre 2026
**Dépôt Git :** `https://github.com/K4izen404/rapports-services-reseaux/tree/tp-smb`

</div>

---

## Table des matières

1. Introduction, architecture et plan d'adressage
2. Organisation du dépôt Git
3. Partie 1 : réseau de base et DHCP (Kea)
4. Partie 2 : DNS (BIND9) et règle NRPT
5. Partie 3 : SSH par clé, XRDP et noVNC
6. Partie 4 : Samba piloté par YAML et chiffrement SMB3
7. Partie 5 : partage Windows, montage permanent et tests
8. Conclusion

---

## 1. Introduction, architecture et plan d'adressage

### 1.1 Objectifs

Ce TP fait fonctionner ensemble, autour du domaine `glsi.lan`, plusieurs services d'infrastructure :

- **Kea DHCPv4**, jamais à l'écoute sur la carte reliée à Internet, avec une réservation pour `cli-linux`.
- **BIND9** : résolution directe, inverse et alias (`fichiers`, `bureau`), et règle **NRPT** côté Windows.
- **SSH par clé uniquement**, **XRDP** et **noVNC** accessibles via `bureau.glsi.lan`.
- **Samba durci** (SMB3 minimum, signature obligatoire, chiffrement exigé sur `direction`, aucun invité), piloté par `spec/matrice-droits.yaml` et un script Python idempotent.
- **Partage Windows `Direction`** créé et nettoyé par scripts PowerShell, monté en permanence sur `cli-linux`.

### 1.2 Architecture

```text
+-----------------------------------------------------------------------------+
|                     PC-WIN (Windows 11, hôte physique)                      |
|  Wi-Fi : accès Internet                                                     |
|  Host-Only VirtualBox : 192.168.56.1/24  (pc-win.glsi.lan)                  |
|  NRPT : .glsi.lan -> 192.168.56.10                                          |
|  Partage SMB : \\pc-win.glsi.lan\Direction                                  |
+------------------------------------+----------------------------------------+
                                     |
                       Réseau Host-Only 192.168.56.0/24
                  +------------------+------------------+
                  |                                     |
+-----------------v-------------------+   +-------------v-------------------+
|          srv (Ubuntu 26.04)         |   |       cli-linux (Ubuntu)        |
|  enp0s3 : NAT, Internet (10.0.2.15) |   |  enp0s3 : Host-Only             |
|  enp0s8 : Host-Only 192.168.56.10   |   |    192.168.56.50 (réservé Kea)  |
|  Kea, BIND9, SSH, XRDP, noVNC, Samba|   |  enp0s8 : carte pont (paquets)  |
|  Alias : fichiers, bureau           |   |  Montage CIFS vers pc-win       |
+-------------------------------------+   +---------------------------------+
```

### 1.3 Plan d'adressage

| Machine | Système | Interface | Adresse | Attribution | Noms DNS |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `srv` | Ubuntu 26.04 LTS | `enp0s8` (Host-Only)<br>`enp0s3` (NAT) | `192.168.56.10/24`<br>`10.0.2.15/24` | Statique (netplan)<br>DHCP VirtualBox | `srv.glsi.lan`<br>`fichiers`, `bureau` (CNAME) |
| `pc-win` | Windows 11 | Host-Only<br>Wi-Fi | `192.168.56.1/24`<br>DHCP box | Statique<br>DHCP box | `pc-win.glsi.lan` |
| `cli-linux` | Ubuntu | `enp0s3` (Host-Only)<br>`enp0s8` (pont) | `192.168.56.50/24`<br>DHCP box | Réservation Kea (`08:00:27:ba:cb:f1`)<br>DHCP box | `cli-linux.glsi.lan` |

---

## 2. Organisation du dépôt Git

Toutes les configurations, la spécification YAML et les scripts sont versionnés. Aucun mot de passe n'est stocké dans le dépôt, les captures ou ce rapport : ils sont représentés par `<MOT_DE_PASSE>`.

```text
smarttech-infra/
├── README.md
├── .gitignore                 # secrets exclus (.env, *.key, *credentials*)
├── config/
│   ├── netplan/99-kea-intnet.yaml
│   ├── kea/kea-dhcp4.conf
│   ├── bind/{named.conf.options, named.conf.local, zones/db.glsi.lan, zones/db.192.168.56}
│   ├── ssh/sshd_config
│   └── samba/smb.conf         # généré par provision-samba.py
├── spec/matrice-droits.yaml   # source de vérité (groupes, utilisateurs, partages)
├── scripts/
│   ├── provision-samba.py     # provisionnement idempotent
│   ├── test-matrice.sh        # tests de la matrice des droits
│   └── windows/{setup-share.ps1, reset-share.ps1}
└── rapport/{rapport.md, images/}
```

---

## 3. Partie 1 : réseau de base et DHCP (Kea)

### 3.1 IP fixe de `srv` (`/etc/netplan/99-kea-intnet.yaml`)

```yaml
network:
  version: 2
  ethernets:
    enp0s8:
      renderer: networkd
      dhcp4: false
      addresses: [192.168.56.10/24]
```

```bash
sudo chmod 600 /etc/netplan/99-kea-intnet.yaml
sudo netplan apply
ip -br a
```

![Netplan de srv](images/01_netplan_srv.png)

![Adresses IP de srv](images/02_ip_srv.png)

### 3.2 Kea DHCPv4 (`/etc/kea/kea-dhcp4.conf`)

Règle absolue : Kea n'écoute que sur `enp0s8` (réseau Host-Only), jamais sur `enp0s3` (Internet). La base de baux est un `memfile`, donc aucun mot de passe de base de données n'est nécessaire.

```json
{
  "Dhcp4": {
    "interfaces-config": { "interfaces": [ "enp0s8" ] },
    "lease-database": { "type": "memfile", "lfc-interval": 3600 },
    "valid-lifetime": 3600, "renew-timer": 900, "rebind-timer": 1800,
    "authoritative": true,
    "subnet4": [{
      "id": 1,
      "subnet": "192.168.56.0/24",
      "pools": [ { "pool": "192.168.56.100 - 192.168.56.200" } ],
      "option-data": [
        { "name": "domain-name-servers", "data": "192.168.56.10" },
        { "name": "domain-name", "data": "glsi.lan" },
        { "name": "domain-search", "data": "glsi.lan" }
      ],
      "reservations": [{
        "hw-address": "08:00:27:ba:cb:f1",
        "ip-address": "192.168.56.50",
        "hostname": "cli-linux"
      }]
    }]
  }
}
```

```bash
sudo kea-dhcp4 -t /etc/kea/kea-dhcp4.conf          # validation syntaxique
sudo systemctl enable --now kea-dhcp4-server
sudo systemctl status kea-dhcp4-server --no-pager
```

![Configuration Kea](images/03_kea_dhcp_conf.png)

![Statut de Kea](images/04_kea_dhcp_status.png)

### 3.3 Réservation constatée sur `cli-linux`

`enp0s3` de `cli-linux` reçoit l'adresse réservée `192.168.56.50/24`.

![IP de cli-linux](images/05_ip_cli_linux.png)

---

## 4. Partie 2 : DNS (BIND9) et règle NRPT

### 4.1 Options (`/etc/bind/named.conf.options`)

BIND écoute sur la boucle locale et sur `192.168.56.10`, limite requêtes et récursion au LAN, interdit les transferts de zone et redirige le reste vers `1.1.1.1` / `8.8.8.8`.

```bind
acl "lan" { 127.0.0.0/8; 192.168.56.0/24; };

options {
    directory "/var/cache/bind";
    listen-on { 127.0.0.1; 192.168.56.10; };
    listen-on-v6 { none; };
    allow-query { lan; };
    recursion yes;
    allow-recursion { lan; };
    allow-transfer { none; };
    forwarders { 1.1.1.1; 8.8.8.8; };
};
```

![named.conf.options](images/06_bind_options.png)

### 4.2 Zones (`/etc/bind/named.conf.local`)

```bind
zone "glsi.lan" {
    type primary;
    file "/etc/bind/zones/db.glsi.lan";
};
zone "56.168.192.in-addr.arpa" {
    type primary;
    file "/etc/bind/zones/db.192.168.56";
};
```

![named.conf.local](images/07_bind_zones.png)

### 4.3 Zone directe et zone inverse

`/etc/bind/zones/db.glsi.lan` :

```bind
$TTL    86400
@   IN  SOA srv.glsi.lan. admin.glsi.lan. (
            2026121301 ; Serial
            3600       ; Refresh
            900        ; Retry
            604800     ; Expire
            86400 )    ; Negative Cache TTL
@         IN  NS     srv.glsi.lan.
srv       IN  A      192.168.56.10
pc-win    IN  A      192.168.56.1
cli-linux IN  A      192.168.56.50
fichiers  IN  CNAME  srv.glsi.lan.
bureau    IN  CNAME  srv.glsi.lan.
```

`/etc/bind/zones/db.192.168.56` :

```bind
$TTL    86400
@   IN  SOA srv.glsi.lan. admin.glsi.lan. ( 2026121301 3600 900 604800 86400 )
@   IN  NS  srv.glsi.lan.
1   IN  PTR pc-win.glsi.lan.
10  IN  PTR srv.glsi.lan.
50  IN  PTR cli-linux.glsi.lan.
```

![Zone directe](images/08_zone_directe.png)

![Zone inverse](images/09_zone_inverse.png)

### 4.4 Validation et tests de résolution

```bash
sudo chown -R root:bind /etc/bind/zones && sudo chmod 640 /etc/bind/zones/db.*
sudo named-checkconf
sudo named-checkzone glsi.lan /etc/bind/zones/db.glsi.lan
sudo named-checkzone 56.168.192.in-addr.arpa /etc/bind/zones/db.192.168.56
sudo systemctl enable --now named && sudo systemctl restart named

for h in srv pc-win cli-linux fichiers bureau; do dig @192.168.56.10 +short $h.glsi.lan; done
for ip in 192.168.56.10 192.168.56.1 192.168.56.50; do dig @192.168.56.10 +short -x $ip; done
```

![Validation des zones](images/10_bind_check_status.png)

La capture suivante montre la résolution directe des trois machines, des alias `fichiers` et `bureau` (qui renvoient `srv.glsi.lan.` puis `192.168.56.10`) et les trois enregistrements PTR.

![Tests DNS sur srv](images/11_tests_dns_srv.png)

Côté client Linux, `cli-linux` a reçu `192.168.56.10` comme serveur DNS et `glsi.lan` comme domaine de recherche par le DHCP :

![DNS sur cli-linux](images/22_dns_cli_linux.png)

### 4.5 Règle NRPT sur Windows

La NRPT (*Name Resolution Policy Table*) envoie uniquement les requêtes `.glsi.lan` vers `192.168.56.10`, sans toucher à la navigation Internet par le Wi-Fi. `nslookup` ignore la NRPT : on teste donc avec `Resolve-DnsName`.

```powershell
Add-DnsClientNrptRule -Namespace ".glsi.lan" -NameServers "192.168.56.10"
Get-DnsClientNrptRule
Resolve-DnsName srv.glsi.lan
Resolve-DnsName bureau.glsi.lan
Test-NetConnection bureau.glsi.lan -Port 3389
```

![Règle NRPT et résolution Resolve-DnsName](images/Capture%20d%27%C3%A9cran%202026-12-14%20022546.png)

![Test de connexion depuis Windows](images/12_nrpt_windows.png)

---

## 5. Partie 3 : SSH par clé, XRDP et noVNC

### 5.1 SSH par clé uniquement

Paires **Ed25519** générées sur `pc-win` et `cli-linux`, clé publique déployée dans `~/.ssh/authorized_keys` de `srv`, puis durcissement de `sshd` :

```bash
ssh-keygen -t ed25519 -C "tp-glsi-lan"
ssh-copy-id -i ~/.ssh/id_ed25519.pub ehiwinter@srv.glsi.lan   # AVANT de couper le mot de passe
```

Extrait de `/etc/ssh/sshd_config` :

```sshconfig
ListenAddress 192.168.56.10
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM yes
```

```bash
sudo sshd -t && sudo systemctl reload ssh
ssh -o BatchMode=yes ehiwinter@srv.glsi.lan "exit 0" && echo "clé OK"
ssh -o PubkeyAuthentication=no ehiwinter@srv.glsi.lan   # doit échouer : Permission denied
```

La capture montre une connexion depuis PowerShell (`pc-win`) vers `srv` (Ubuntu 26.04.1 LTS) sans demande de mot de passe.

![Clé Ed25519 sur pc-win](images/Capture%20d%27%C3%A9cran%202026-12-14%20003614.png)

![Clé Ed25519 sur cli-linux](images/Capture%20d%27%C3%A9cran%202026-12-14%20003833.png)

![SSH depuis pc-win](images/13_ssh_cles_connexion.png)

![SSH depuis cli-linux vers srv](images/Capture%20d%27%C3%A9cran%202026-12-14%20021013.png)

### 5.2 XRDP (port 3389)

```bash
echo "xfce4-session" > ~/.xsession
sudo adduser xrdp ssl-cert
sudo systemctl enable --now xrdp
sudo ss -tlnp | grep 3389
```

![xrdp actif](images/14_xrdp_service.png)

Connexion depuis le client Bureau à distance de Windows vers `bureau.glsi.lan` (écran de login xrdp) :

![XRDP depuis Windows](images/15_xrdp_windows.png)

### 5.3 TigerVNC et noVNC (port 6080)

TigerVNC écoute uniquement en local (écran `:2`, port 5902) et `websockify` expose noVNC sur le port 6080 :

```bash
vncserver :2 -geometry 1280x800 -depth 24 -localhost yes
websockify --web=/usr/share/novnc/ 6080 localhost:5902 &
ss -tlnp | grep -E "5902|6080"
```

Accès navigateur : `http://bureau.glsi.lan:6080/vnc.html`.

![Page noVNC sur bureau.glsi.lan:6080](images/Capture%20d%27%C3%A9cran%202026-12-14%20025904.png)

![noVNC dans le navigateur](images/16_vnc_novnc.png)

---

## 6. Partie 4 : Samba piloté par YAML et chiffrement SMB3

### 6.1 Matrice des droits

| Utilisateur | Groupes | `projets` | `direction` | `homes` |
| :--- | :--- | :---: | :---: | :---: |
| Invité | aucun (`map to guest = never`) | refusé | refusé | refusé |
| `bouki` | `glsi` | rw | **refusé** | rw (privé) |
| `toto` | `glsi` | rw | **refusé** | rw (privé) |
| `dg` | `glsi`, `direction` | rw | **rw (chiffré)** | rw (privé) |

`spec/matrice-droits.yaml` (mots de passe masqués) :

```yaml
groupes: [glsi, direction]

utilisateurs:
  - { nom: bouki, mot_de_passe: "<MOT_DE_PASSE>", groupes: [glsi] }
  - { nom: toto,  mot_de_passe: "<MOT_DE_PASSE>", groupes: [glsi] }
  - { nom: dg,    mot_de_passe: "<MOT_DE_PASSE>", groupes: [glsi, direction] }

partages:
  projets:
    chemin: /srv/samba/projets
    groupe_proprietaire: glsi
    chiffrement: desired
    droits: { glsi: rw, direction: rw }
  direction:
    chemin: /srv/samba/direction
    groupe_proprietaire: direction
    chiffrement: required
    droits: { glsi: none, direction: rw }
  homes:
    chemin: /home
    chiffrement: desired
    droits: { glsi: rw, direction: rw }
```

![smbd actif](images/17_samba_status.png)

![Fichier YAML (mots de passe masqués)](images/18_matrice_yaml.png)

### 6.2 Script de provisionnement idempotent (`scripts/provision-samba.py`)

Le script lit le YAML et peut être relancé sans erreur ni doublon (ajout d'un utilisateur en démonstration). Il : crée les groupes manquants, crée ou met à jour les comptes système et Samba, crée les dossiers en `root:<groupe>` avec SGID `2770`, génère `smb.conf` (réseau interne uniquement, SMB3 minimum, signature obligatoire, aucun invité), valide avec `testparm` et redémarre `smbd`.

```python
#!/usr/bin/env python3
import os, subprocess, yaml

SPEC_PATH = "/opt/projet-glsi/spec/matrice-droits.yaml"
SMB_CONF = "/etc/samba/smb.conf"

def run(cmd, input_text=None):
    subprocess.run(cmd, input=input_text, text=True, check=True)

def group_exists(name):
    return subprocess.run(["getent", "group", name], stdout=subprocess.DEVNULL).returncode == 0

def user_exists(name):
    return subprocess.run(["id", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0

with open(SPEC_PATH, encoding="utf-8") as f:
    spec = yaml.safe_load(f)

# 1. Groupes Linux
for grp in spec.get("groupes", []):
    if not group_exists(grp):
        run(["groupadd", grp]); print(f"[+] Groupe créé : {grp}")
    else:
        print(f"[=] Groupe déjà présent : {grp}")

# 2. Utilisateurs système + Samba
for u in spec.get("utilisateurs", []):
    uname, pwd = u["nom"], u["mot_de_passe"]
    grps = ",".join(u.get("groupes", []))
    if not user_exists(uname):
        run(["useradd", "-m", "-s", "/bin/bash", "-G", grps, uname])
    else:
        run(["usermod", "-G", grps, uname])
    run(["smbpasswd", "-a", "-s", uname], input_text=f"{pwd}\n{pwd}\n")
    run(["smbpasswd", "-e", uname])

# 3. Dossiers de partage (SGID 2770)
partages = spec.get("partages", {})
for nom, cfg in partages.items():
    if nom == "homes":
        continue
    os.makedirs(cfg["chemin"], exist_ok=True)
    run(["chown", f"root:{cfg['groupe_proprietaire']}", cfg["chemin"]])
    run(["chmod", "2770", cfg["chemin"]])

# 4. Génération de smb.conf
lines = [
    "[global]", "   workgroup = GLSI", "   server string = Serveur Samba GLSI",
    "   netbios name = SRV",
    "   netbios aliases = srv.glsi.lan fichiers.glsi.lan bureau.glsi.lan",
    "   interfaces = 127.0.0.1 192.168.56.10", "   bind interfaces only = yes",
    "   security = user", "   map to guest = never", "   restrict anonymous = 2",
    "   server min protocol = SMB3", "   server signing = required",
    "   idmap config * : backend = tdb", "",
]
for nom, cfg in partages.items():
    chiffrement = cfg.get("chiffrement", "desired")
    droits = cfg.get("droits", {})
    valid = [f"@{g}" for g, d in droits.items() if d != "none"]
    write = [f"@{g}" for g, d in droits.items() if d == "rw"]
    if nom == "homes":
        lines += ["[homes]", "   comment = Repertoires personnels", "   browseable = no",
                  "   read only = no", "   create mask = 0600", "   directory mask = 0700",
                  "   valid users = %S", f"   server smb encrypt = {chiffrement}", ""]
    else:
        lines += [f"[{nom}]", f"   comment = Partage {nom}", f"   path = {cfg['chemin']}",
                  f"   force group = {cfg['groupe_proprietaire']}",
                  "   create mask = 0660", "   directory mask = 02770",
                  f"   valid users = {' '.join(valid)}", f"   write list = {' '.join(write)}",
                  f"   server smb encrypt = {chiffrement}", ""]

with open(SMB_CONF, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))

run(["testparm", "-s"])
run(["systemctl", "restart", "smbd"])
print("[OK] Configuration Samba validée et service smbd redémarré.")
```

```bash
sudo python3 /opt/projet-glsi/scripts/provision-samba.py
```

![Début du script](images/19_script_provision_py.png)

La sortie de `testparm -s` confirme `server min protocol = SMB3`, `server signing = required`, `restrict anonymous = 2`, `server smb encrypt = required` sur `[direction]` et la fin `[OK] Configuration Samba validée`.

![Exécution du script](images/20_exec_provision_samba.png)

### 6.3 Tests locaux sur `srv`

```bash
smbclient //192.168.56.10/projets -N -c "ls"                      # invité
smbclient //192.168.56.10/projets   -U bouki%<MOT_DE_PASSE> -c "ls"
smbclient //192.168.56.10/direction -U bouki%<MOT_DE_PASSE> -c "ls"   # doit être refusé
smbclient //192.168.56.10/projets   -U dg%<MOT_DE_PASSE> -c "ls"
```

Résultats : l'accès anonyme est refusé au niveau du partage (`NT_STATUS_ACCESS_DENIED`) ; `bouki` accède à `projets` mais pas à `direction` ; `dg` accède à `projets`.

![Tests Samba sur srv](images/21_tests_smb_srv.png)

### 6.4 Preuve du chiffrement SMB3 (`tcpdump` avant / après)

Objectif : prouver que `server smb encrypt = required` rend le contenu illisible sur le réseau. On transfère un fichier contenant la chaîne témoin `CONFIDENTIEL_SMARTTECH` vers `//srv.glsi.lan/direction`, une fois sans chiffrement, une fois avec.

```bash
# --- AVANT : chiffrement désactivé temporairement sur [direction] ---
sudo true
sudo tcpdump -i any -w /tmp/avant.pcap port 445 & smbclient //192.168.56.10/direction -U dg -c 'put /tmp/note.txt note.txt'
sudo pkill -INT tcpdump
sleep 1
strings /tmp/avant.pcap | grep CONFIDENTIEL

# --- APRÈS : server smb encrypt = required, réapplication de la matrice ---
sudo python3 /opt/projet-glsi/scripts/provision-samba.py
sudo true
sudo tcpdump -i any -w /tmp/apres.pcap port 445 & smbclient -e //192.168.56.10/direction -U dg -c 'put /tmp/note.txt note2.txt'
sudo pkill -INT tcpdump
sleep 1
strings /tmp/apres.pcap | grep CONFIDENTIEL || echo "[OK] Aucune donnee en clair : trafic chiffre SMB3"                                           # session chiffrée
```

![tcpdump après chiffrement : aucune donnée en clair](images/Image%20coll%C3%A9e%20%286%29.png)

![Exécution de provision-samba.py (1/2)](images/Image%20coll%C3%A9e%20%284%29.png)

![Exécution de provision-samba.py (2/2)](images/Image%20coll%C3%A9e%20%285%29.png)

---

## 7. Partie 5 : partage Windows, montage permanent et tests

### 7.1 Scripts PowerShell

`scripts/windows/setup-share.ps1` désactive SMBv1, crée le groupe `Direction` et l'utilisateur `dg`, verrouille les droits NTFS de `C:\Partages\Direction` et crée le partage chiffré :

```powershell
$ErrorActionPreference = "Stop"
$ShareName = "Direction"; $SharePath = "C:\Partages\Direction"
$GroupName = "Direction"; $UserName = "dg"
$Password  = Read-Host "Mot de passe de dg" -AsSecureString   # jamais en clair dans le script

Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force

if (-not (Get-LocalGroup -Name $GroupName -ErrorAction SilentlyContinue)) {
    New-LocalGroup -Name $GroupName -Description "Groupe Direction SMARTTECH" | Out-Null }
if (-not (Get-LocalUser -Name $UserName -ErrorAction SilentlyContinue)) {
    New-LocalUser -Name $UserName -Password $Password -PasswordNeverExpires | Out-Null }
Add-LocalGroupMember -Group $GroupName -Member $UserName -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Path $SharePath -Force | Out-Null
$acl = Get-Acl $SharePath
$acl.SetAccessRuleProtection($true, $false)
$acl.Access | ForEach-Object { $acl.RemoveAccessRule($_) | Out-Null }
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("Administrateurs","FullControl","ContainerInherit,ObjectInherit","None","Allow")))
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($GroupName,"Modify","ContainerInherit,ObjectInherit","None","Allow")))
Set-Acl -Path $SharePath -AclObject $acl

if (Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue) { Remove-SmbShare -Name $ShareName -Force }
New-SmbShare -Name $ShareName -Path $SharePath -FullAccess $GroupName -EncryptData $true | Out-Null
Write-Host "[OK] Partage Windows Direction configuré." -ForegroundColor Green
```

`scripts/windows/reset-share.ps1` remet le poste en état en fin de TP :

```powershell
Remove-SmbShare -Name "Direction" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Partages\Direction" -Recurse -Force -ErrorAction SilentlyContinue
Remove-LocalGroupMember -Group "Direction" -Member "dg" -ErrorAction SilentlyContinue
Remove-LocalUser -Name "dg" -ErrorAction SilentlyContinue
Remove-LocalGroup -Name "Direction" -ErrorAction SilentlyContinue
Get-DnsClientNrptRule | Where-Object { $_.Namespace -eq ".glsi.lan" } | Remove-DnsClientNrptRule -Force
net use * /delete /y | Out-Null
Write-Host "[OK] Poste Windows remis en état." -ForegroundColor Yellow
```

Exécution du script de configuration (partage `Direction` créé sur `C:\Partages\Direction`) :

![Exécution de setup-share.ps1](images/25_setup_share_windows.png)

Depuis Windows, accès au serveur Samba de `srv` par le nom `bureau.glsi.lan` : le lecteur `Z:` est connecté à `\\bureau.glsi.lan\projets` (écriture d'un fichier test réussie) et `net view` liste les partages `bouki`, `direction` et `projets` :

![Accès SMB depuis Windows](images/26_acces_smb_windows.png)

### 7.2 Montage permanent du partage Windows sur `cli-linux`

Le partage `//pc-win.glsi.lan/Direction` est monté dans `/mnt/win-direction` via `/etc/fstab`, avec un fichier d'identifiants protégé (`chmod 600`) et SMB 3 avec chiffrement (`seal`) :

```bash
sudo mkdir -p /mnt/win-direction
sudo install -m 600 /dev/null /root/.smbcredentials-win
sudo nano /root/.smbcredentials-win          # username=dg / password=<MOT_DE_PASSE>

echo "//pc-win.glsi.lan/Direction /mnt/win-direction cifs credentials=/root/.smbcredentials-win,vers=3.0,seal,uid=1000,gid=1000,file_mode=0660,dir_mode=0770,_netdev,nofail 0 0" | sudo tee -a /etc/fstab

sudo systemctl daemon-reload && sudo mount -a
df -hT /mnt/win-direction
```

Test réalisé sur `cli-linux` : montage de `//srv.glsi.lan/projets` avec l'utilisateur `bouki`, création d'un fichier et vérification.

![Montage CIFS sur cli-linux (mot de passe masqué)](images/23_mount_cifs_cli_linux.png)

![Ajout de l'entrée fstab et montage du partage Direction](images/Image%20coll%C3%A9e%20%287%29.png)

![État du montage après redémarrage](images/Image%20coll%C3%A9e%20%288%29.png)

### 7.3 Tests automatisés depuis `cli-linux`

Le script `test-matrice.sh` teste chaque couple utilisateur / partage de la matrice (invité refusé, accès autorisés, accès bloqués). Résultat obtenu : **10 réussis / 0 échec**.

```bash
sudo ./test-matrice.sh
```

![Tests de la matrice (mots de passe masqués)](images/24_test_matrice_10_sur_10.png)

```bash
#!/usr/bin/env bash
set -u
echo "=== 1. IP & DNS ==="
ip -4 a show scope global
cat /etc/resolv.conf
echo "=== 2. DNS ==="
getent hosts srv.glsi.lan pc-win.glsi.lan bureau.glsi.lan fichiers.glsi.lan || true
echo "=== 3. PORTS SMB/SSH ==="
nc -zv -w2 192.168.56.10 22 445 || true
echo "=== 4. MONTAGE DIRECTION ==="
df -hT /mnt/win-direction || true
echo "=== 5. SSH CLE ==="
ssh -o BatchMode=yes -o ConnectTimeout=5 ehiwinter@192.168.56.10 "echo SSH_KEY_OK" || echo "SSH_KEY_FAIL"
```
Ce script (~/test-infra.sh) sert à vérifier d'un seul coup que l'infrastructure réseau et le partage fonctionnent sur votre machine (cli-linux), en lançant 5 contrôles à la suite sans s'arrêter en cas d'erreur sur un test.

La ligne set -u demande au shell de signaler une erreur si une variable non définie est utilisée, et || true sur certaines commandes évite que le script affiche un code d'échec bloquant quand un test échoue.

1. IP & DNS (ip -br a) : affiche l'adresse IPv4 de la machine (pour vérifier qu'elle a bien la bonne IP, par exemple 192.168.56.50) 

2. DNS (getent hosts ...) : vérifie que les noms du lab (srv.glsi.lan, pc-win.glsi.lan, bureau.glsi.lan, fichiers.glsi.lan) se traduisent bien en adresses IP.

3. PORTS SMB/SSH (nc -zv -w2 192.168.56.10 22 445) : teste rapidement (timeout de 2 secondes) si le serveur 192.168.56.10 répond sur le port 22 (SSH) et le port 445 (SMB/Samba).

4. MONTAGE DIRECTION (df -hT /mnt/win-direction) : vérifie si le partage Windows Direction est bien monté dans /mnt/win-direction, avec son type de système de fichiers et l'espace disponible.

5. SSH CLE (ssh -o BatchMode=yes ...) : teste la connexion SSH vers ehiwinter@192.168.56.10 uniquement par clé (sans demander de mot de passe interactif) et affiche SSH_KEY_OK si ça passe, ou SSH_KEY_FAIL sinon.

![Exécution de test-infra.sh sur cli-linux](images/Image%20coll%C3%A9e%20%289%29.png)

---

## 8. Conclusion

L'infrastructure `glsi.lan` met en œuvre les services demandés : DHCP Kea limité au réseau interne avec réservation pour `cli-linux`, DNS direct, inverse et alias, accès distants par SSH, XRDP et noVNC, serveur Samba durci (SMB3, signature, chiffrement sur `direction`, aucun invité) et partage Windows `Direction` géré par scripts. Le couple `matrice-droits.yaml` et `provision-samba.py` permet d'ajouter un utilisateur en quelques secondes, et les tests vérifient immédiatement la conformité.
