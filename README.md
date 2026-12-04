# TP — Service DHCP avec Kea

**Établissement** : ESP / UCAD — Licence 3 GLSI
**Cours** : Services Réseaux Avancés — Dr GUEYE (partie II, chapitre 1)
**Étudiant** : Mamadou

---

## Sommaire

1. [Objectif](#1-objectif)
2. [Architecture](#2-architecture)
3. [Préparation du serveur](#3-préparation-du-serveur)
4. [Réseau de laboratoire](#4-réseau-de-laboratoire)
5. [Étape 1 — Configuration de Kea](#5-étape-1--configuration-de-kea)
6. [Étape 2 — Validation et redémarrage](#6-étape-2--validation-et-redémarrage)
7. [Mise en place des clients](#7-mise-en-place-des-clients)
8. [Étape 3 — Observation du DORA](#8-étape-3--observation-du-dora)
9. [Étape 4 — La MAC réservée reçoit toujours la même adresse](#9-étape-4--la-mac-réservée-reçoit-toujours-la-même-adresse)
10. [Étape 5 — Stockage en base et API REST](#10-étape-5--stockage-en-base-et-api-rest)
11. [Problèmes rencontrés et solutions](#11-problèmes-rencontrés-et-solutions)
12. [Conclusion](#12-conclusion)

---

## 1. OBJECTIF

Mettre en place un serveur DHCP **Kea** (IPv4) qui fournit aux clients : une adresse, un masque, une passerelle, un DNS, une plage d'adresses et une durée de bail. Les baux sont stockés dans une base **MariaDB** (IP, MAC, durée du bail) et consultables par l'API REST de Kea.

Les cinq étapes du TP :

1. définir le subnet, le pool et une réservation par adresse MAC ;
2. valider la syntaxe (`kea-dhcp4 -t`) puis redémarrer le service ;
3. observer le DORA (Discover, Offer, Request, ACK) ;
4. vérifier que la MAC réservée reçoit toujours la même adresse ;
5. basculer vers MySQL/MariaDB (`kea-admin db-init`) et interroger l'API REST (`lease4-get-all`).

---

## 2. ARCHITECTURE

La consigne demande 3 machines : un serveur DHCP et deux clients, sur un réseau isolé. Tout tourne sur un hôte Ubuntu avec KVM/libvirt (virt-manager).

| Machine | Rôle | Interface | Adresse | MAC |
|---|---|---|---|---|
| `ubuntu-rsx` | Serveur DHCP (Kea 2.4.1 + MariaDB 10.11) | `enp7s0` (réseau `dhcp4`) | `192.168.10.1/24` (statique) | `52:54:00:1b:1c:67` |
| `ubuntu24` | Client 1, MAC réservée | `enp1s0` | `192.168.10.50` (réservation) | `52:54:00:50:dd:4e` |
| `ubuntu-client2` | Client 2, adresse du pool | `enp1s0` | `192.168.10.100-200` (pool) | `52:54:00:2d:c8:99` |

- `ubuntu-rsx` possède aussi `enp1s0` sur le réseau NAT de libvirt (`192.168.122.116/24`) pour accéder à internet.
- Le réseau virtuel `dhcp4` est de type **isolé, sans IPv4 ni DHCP libvirt**, pour que Kea soit le seul serveur DHCP.
- Les clients `ubuntu24` et `ubuntu-client2` viennent d'une VM VirtualBox convertie en qcow2 puis clonée.

---

## 3. PRÉPARATION DU SERVEUR

État réseau initial de `ubuntu-rsx` (accès internet par la carte NAT) :

![État réseau initial](images/01-etat-reseau-initial.png)

![Test de connectivité internet](images/02-ping-internet.png)

Installation des paquets :

```bash
sudo apt install kea-dhcp4-server mariadb-server kea-admin -y
```

Version installée et état du service (configuration par défaut) :

![Version de Kea](images/03-kea-version.png)

![Statut du service avec la configuration par défaut](images/04-statut-service-defaut.png)

Sauvegarde du fichier d'origine avant modification :

```bash
cd /etc/kea
cp kea-dhcp4.conf kea-dhcp4.conf.old
```

![Sauvegarde de la configuration d'origine](images/05-sauvegarde-conf.png)

---

## 4. RÉSEAU DE LABORATOIRE

### 4.1 Réseau libvirt isolé

Le réseau virtuel `dhcp4` est de type **isolé**, avec l'IPv4 **décoché**, de façon à ce que libvirt ne lance pas son propre DHCP (voir le problème 6). La 2ᵉ carte du serveur est ajoutée sur ce réseau :

![Ajout de la 2ᵉ carte du serveur sur le réseau de labo (le réseau portait alors le nom dhcp-lab)](images/06-ajout-carte-serveur.png)

### 4.2 Adresse statique du serveur

La carte `enp7s0` est visible mais sans adresse :

![enp7s0 DOWN, sans adresse](images/07-enp7s0-down.png)

On lui donne `192.168.10.1/24` de façon permanente avec netplan (`/etc/netplan/60-lab.yaml`) :

```yaml
network:
  version: 2
  ethernets:
    enp7s0:
      addresses: [192.168.10.1/24]
```

```bash
sudo chmod 600 /etc/netplan/60-lab.yaml
sudo netplan apply
ip -br a
```

![Création du fichier netplan et résultat](images/08-netplan-serveur.png)

---

## 5. ÉTAPE 1 — CONFIGURATION DE KEA

Kea est configuré pour écouter sur l'interface du réseau de labo, `enp7s0` :

![Interface d'écoute de Kea](images/09-interface-ecoute.png)

Le fichier `/etc/kea/kea-dhcp4.conf` **remplace** la configuration de départ (`memfile`, `enp1s0`, sans réservation). Il regroupe l'interface, le socket de contrôle, le hook des commandes de baux, la base MariaDB, le subnet, le pool, la réservation et les options.

```json
{
  "Dhcp4": {
    "interfaces-config": { "interfaces": [ "enp7s0" ] },
    "control-socket": {
      "socket-type": "unix",
      "socket-name": "/run/kea/kea4-ctrl-socket"
    },
    "hooks-libraries": [
      { "library": "/usr/lib/x86_64-linux-gnu/kea/hooks/libdhcp_lease_cmds.so" }
    ],
    "lease-database": {
      "type": "mysql",
      "name": "kea",
      "user": "kea",
      "password": "passer123@",
      "host": "127.0.0.1",
      "port": 3306
    },
    "valid-lifetime": 3600,
    "renew-timer": 900,
    "rebind-timer": 1800,
    "authoritative": true,
    "subnet4": [
      {
        "id": 1,
        "subnet": "192.168.10.0/24",
        "pools": [ { "pool": "192.168.10.100 - 192.168.10.200" } ],
        "reservations": [
          {
            "hw-address": "52:54:00:50:dd:4e",
            "ip-address": "192.168.10.50",
            "hostname": "client-reserve"
          }
        ],
        "option-data": [
          { "name": "routers", "data": "192.168.10.1" },
          { "name": "domain-name-servers", "data": "1.1.1.1, 8.8.8.8" },
          { "name": "domain-name", "data": "glsi.local" }
        ]
      }
    ]
  }
}
```

Le nom de domaine retenu est `glsi.local`.

Capture du haut du fichier (interface, socket, hook, base de données, timers) :

![Haut du fichier de configuration](images/10-conf-haut-fichier.png)

Capture du subnet, du pool et de la réservation par MAC :

![Subnet, pool et réservation](images/11-subnet-pool-reservation.png)

| Paramètre | Rôle |
|---|---|
| `subnet` | réseau géré : `192.168.10.0/24` |
| `pool` | plage distribuée dynamiquement : `.100` à `.200` |
| `reservations` | associe la MAC `52:54:00:50:dd:4e` à `192.168.10.50`, **hors du pool** |
| `routers` | passerelle donnée aux clients : `192.168.10.1` |
| `domain-name-servers` | DNS : `1.1.1.1` et `8.8.8.8` |
| `valid-lifetime` | durée du bail : 3600 s (renouvellement à 900 s, rebind à 1800 s) |

---

## 6. ÉTAPE 2 — VALIDATION ET REDÉMARRAGE

```bash
kea-dhcp4 -t /etc/kea/kea-dhcp4.conf
systemctl restart kea-dhcp4-server
systemctl status kea-dhcp4-server
```

La syntaxe est acceptée et le service est `active (running)` :

![Validation de la syntaxe, redémarrage et statut du service](images/12-validation-redemarrage.png)

---

## 7. MISE EN PLACE DES CLIENTS

### 7.1 Création de la VM `ubuntu24`

Pour économiser la RAM, le disque d'une VM Ubuntu Server VirtualBox a été converti en qcow2 :

```bash
sudo qemu-img convert -p -f vdi -O qcow2 \
  "/home/k4izen404/VirtualBox VMs/admin_system/admin_system/admin_system.vdi" \
  /var/lib/libvirt/images/ubuntu-client.qcow2
```

Création de la VM `ubuntu24` en important l'image : 1 Go de RAM, 1 CPU, réseau `dhcp4` isolé :

![Création de la VM ubuntu24](images/13-creation-vm-ubuntu24.png)

Carte réseau de `ubuntu24` : MAC `52:54:00:50:dd:4e`, réseau `dhcp4` :

![Carte réseau de ubuntu24](images/14-carte-ubuntu24.png)

### 7.2 Configuration réseau du client

Après conversion, l'interface s'appelle `enp1s0` (au lieu de `enp0s3`). Fichier `/etc/netplan/99-lab.yaml` :

```yaml
network:
  version: 2
  ethernets:
    enp1s0:
      dhcp4: true
```

![Fichier netplan du client](images/15-netplan-client.png)

L'interface passe `UP` :

![Interface du client UP après netplan apply](images/16-client-interface-up.png)

### 7.3 Deuxième client

`ubuntu-client2` est un **clone** de `ubuntu24`, avec une **MAC différente** générée automatiquement : `52:54:00:2d:c8:99`. Kea ne la connaît pas, elle reçoit donc une adresse du pool.

![Carte réseau de ubuntu-client2](images/17-carte-client2.png)

---

## 8. ÉTAPE 3 — OBSERVATION DU DORA

Écoute sur le serveur :

```bash
sudo tcpdump -ni enp7s0 port 67 or port 68
```

Les échanges BOOTP/DHCP des deux clients apparaissent : `ubuntu24` (`52:54:00:50:dd:4e`) reçoit des réponses vers `192.168.10.50`, `ubuntu-client2` (`52:54:00:2d:c8:99`) vers `192.168.10.101`.

![Capture tcpdump des échanges DHCP des deux clients](images/18-dora-tcpdump.png)

`tcpdump` sans option détaillée n'indique pas le type de message. Le **journal de Kea** donne le déroulement du DORA pour le client réservé : `DHCP4_LEASE_ADVERT` correspond à l'**Offer** et `DHCP4_LEASE_ALLOC` à l'**ACK** :

```text
Dec 04 10:09:11 ... DHCP4_LEASE_ADVERT [hwtype=1 52:54:00:50:dd:4e] ...: lease
Dec 04 10:09:11 ... DHCP4_LEASE_ALLOC  [hwtype=1 52:54:00:50:dd:4e] ...: lease
Dec 04 12:41:11 ... DHCP4_LEASE_ADVERT [hwtype=1 52:54:00:50:dd:4e] ...: lease
Dec 04 12:41:11 ... DHCP4_LEASE_ALLOC  [hwtype=1 52:54:00:50:dd:4e] ...: lease
```

Commande utilisée :

```bash
journalctl -u kea-dhcp4-server --no-pager | grep -E "50:dd:4e|LEASE_ALLOC"
```

---

## 9. ÉTAPE 4 — LA MAC RÉSERVÉE REÇOIT TOUJOURS LA MÊME ADRESSE

Le journal montre `192.168.10.50` pour la MAC `52:54:00:50:dd:4e` à chaque cycle (10:09, 12:41, 12:45), jamais une adresse du pool. Côté client, `ubuntu24` a bien `192.168.10.50/24` (VM du bas), tandis que `ubuntu-client2` (VM du haut) a une adresse du pool :

![ubuntu24 en 192.168.10.50, ubuntu-client2 en 192.168.10.101](images/19-reservation-ip-50.png)

L'adresse est **hors du pool** (`.100` à `.200`) : Kea ne la donnera jamais à un autre client.

### Cas du pool — client sans réservation

`ubuntu-client2` (MAC non réservée) reçoit la première adresse libre du pool, `192.168.10.100` :

![ubuntu-client2 reçoit 192.168.10.100](images/25-client-pool-100.png)

Après un nouveau cycle DHCP, son adresse est devenue `192.168.10.101`. Un client du pool n'a **pas d'adresse garantie**, contrairement au client réservé.

![Nouveau cycle DHCP : ubuntu-client2 passe à 192.168.10.101](images/27-nouveau-cycle-101.png)

---

## 10. ÉTAPE 5 — STOCKAGE EN BASE ET API REST

### 10.1 Base MariaDB

Création de la base `kea` et de l'utilisateur `kea` :

![Création de la base et de l'utilisateur](images/20-mariadb-creation-base.png)

Les deux premières commandes échouent (`ERROR 1064`) à cause d'une faute de frappe (`databse`, `identify` à la place de `identified`) ; elles sont refaites correctement juste après (`Query OK`).

![Base kea présente](images/21-show-databases.png)

Autorisation des fonctions stockées pour l'initialisation du schéma :

```sql
SET GLOBAL log_bin_trust_function_creators = 1;
```

Initialisation du schéma avec l'outil de Kea :

```bash
kea-admin db-init mysql -u kea -p 'passer123@' -n kea
```

![Initialisation du schéma avec kea-admin db-init](images/22-db-init.png)

Les tables sont créées (dont `lease4`) :

![Tables de la base kea](images/23-show-tables.png)

### 10.2 Contrôle Agent et API REST

Installation et configuration de `kea-ctrl-agent` (port 8000, socket `/run/kea/kea4-ctrl-socket`) :

```bash
sudo apt install kea-ctrl-agent
```

![Statut de kea-ctrl-agent](images/24-ctrl-agent-statut.png)

Les commandes de baux (`lease4-get-all`, `lease4-del`) demandent le hook `libdhcp_lease_cmds.so`, déjà chargé dans la configuration de l'étape 1.

### 10.3 Client du pool

L'API `lease4-get-all` et la table `lease4` donnent le même résultat : `192.168.10.100`, MAC `5254002DC899`, bail de 3600 s.

```bash
curl -s -X POST -H "Content-Type: application/json" \
  -d '{"command":"lease4-get-all","service":["dhcp4"]}' http://127.0.0.1:8000 | python3 -m json.tool

sudo mysql -e "SELECT INET_NTOA(address) AS ip, HEX(hwaddr) AS mac, valid_lifetime FROM kea.lease4;"
```

![API lease4-get-all et table lease4 pour le client du pool](images/26-api-lease4-pool.png)

### 10.4 Client réservé

La table `lease4` contient `192.168.10.50` avec la MAC `52540050DD4E` :

```bash
sudo mysql -e "SELECT INET_NTOA(address) AS ip, HEX(hwaddr) AS mac, hostname, valid_lifetime FROM kea.lease4;"
```

![Table lease4 pour le client réservé](images/28-api-lease4-reserve.png)

### 10.5 Pourquoi un seul bail à la fois dans la table ?

La table n'est pas limitée à un élément : elle contient les **baux actifs** à un instant donné. Lorsqu'un client envoie un `DHCPRELEASE` (par exemple lors d'un `netplan apply`), Kea supprime son bail. Le journal l'indique :

```text
DHCP4_RELEASE [hwtype=1 52:54:00:50:dd:4e] ...: address 192.168.10.50 w...
DHCP4_RELEASE_EXPIRED [hwtype=1 52:54:00:50:dd:4e] ...: address 192.168.10.50 e...
```

C'est pourquoi les captures de `lease4` montrent tantôt le client réservé, tantôt le client du pool : celui qui vient de libérer son adresse disparaît de la table. Le journal, lui, garde l'historique de toutes les attributions.

---

## 11. PROBLÈMES RENCONTRÉS ET SOLUTIONS

| # | Problème | Cause | Solution |
|---|---|---|---|
| 1 | `-t` échoue : « expecting memfile or mysql or postgresql » | Le bloc copié du cours contient des fautes : `lease-databse`, `pappssword` et `"type": "mariadb"` | Corriger en `lease-database`, `password` et `"type": "mysql"` |
| 2 | `Can't connect to local MySQL server through socket ... (13)` | AppArmor refuse l'accès de `kea-dhcp4` au socket MariaDB | Connexion TCP : `"host": "127.0.0.1"` et création de l'utilisateur `'kea'@'127.0.0.1'` (compte distinct de `'kea'@'localhost'`) |
| 3 | `lease4-get-all` : « command not supported » | Le hook de commandes de baux n'est pas chargé | Ajouter `libdhcp_lease_cmds.so` dans `hooks-libraries` |
| 4 | `reservation-add` impossible | Le hook `host_cmds` n'existe pas dans les paquets Ubuntu | Définir la réservation dans le JSON, comme demandé à l'étape 1 |
| 5 | Subnet non aligné avec l'interface | `192.168.10.0/24` ne correspondait pas à `enp1s0` (`192.168.122.x`) | Ajout d'une 2ᵉ carte `enp7s0` sur un réseau libvirt isolé |
| 6 | Un autre DHCP répond aux clients | Réseau libvirt créé avec IPv4/DHCP activés (`192.168.100.0/24`) : libvirt lance son propre DHCP (dnsmasq), qui répond avant Kea | Réseau recréé en mode isolé, IPv4 décoché (section 4.1) |

**Problème 1** — `lease4-get-all` ne peut pas joindre Kea, le service est tombé (`exit-code`) et `-t` indique l'erreur de syntaxe sur le type de base :

![Service tombé et erreur de syntaxe sur le type de base](images/29-pb-type-mariadb.png)

Fichier corrigé avec `"type": "mysql"` :

![Fichier corrigé avec type mysql](images/30-pb-conf-corrigee.png)

**Problème 2** — Création de l'utilisateur sur `127.0.0.1` :

![Création de l'utilisateur kea@127.0.0.1](images/31-pb-user-127.png)

Passage de `localhost` à `127.0.0.1` dans la configuration de Kea, puis validation et redémarrage :

![Passage de localhost à 127.0.0.1](images/32-pb-host-127.png)

**Problème 6** — Première tentative de création du réseau, avec IPv4 et DHCPv4 activés :

![Réseau créé avec IPv4 et DHCPv4 activés](images/33-pb-dhcp-libvirt.png)

---

## 12. CONCLUSION

- Kea fonctionne avec le backend MariaDB et son API REST (`lease4-get-all`, `lease4-del`).
- Le client `ubuntu24` reçoit toujours `192.168.10.50` grâce à la réservation par MAC, hors du pool.
- Le client `ubuntu-client2`, sans réservation, reçoit une adresse du pool (`192.168.10.100-200`).
- Les baux sont stockés avec IP, MAC et durée dans la table `lease4`.

Les principales difficultés : fautes dans le bloc copié du cours, AppArmor sur le socket MariaDB, hook `lease_cmds` à charger, DHCP intégré de libvirt.
