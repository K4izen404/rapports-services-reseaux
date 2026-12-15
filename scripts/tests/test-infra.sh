#!/usr/bin/env bash
# Commande unique de tests, à lancer sur cli-linux :  sudo SECRETS=./secrets.env bash scripts/tests/test-infra.sh
# Variables : SRV_IP, CLI_IP, SSH_USER, SECRETS (fichier des mots de passe, hors dépôt), SPEC
set -uo pipefail

SRV_IP="${SRV_IP:-192.168.56.10}"
CLI_IP="${CLI_IP:-192.168.56.50}"
SSH_USER="${SSH_USER:-ehiwinter}"
SECRETS="${SECRETS:-/etc/glsi/secrets.env}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SPEC="${SPEC:-$HERE/../../spec/matrice-droits.yaml}"

# shellcheck source=/dev/null
if [ -r "$SECRETS" ]; then set -a; . "$SECRETS"; set +a; fi

PASS=0; FAIL=0
ok()  { echo "[OK]     $1"; PASS=$((PASS+1)); }
ko()  { echo "[ÉCHEC]  $1"; FAIL=$((FAIL+1)); }
check()     { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi; }
check_not() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ko "$d"; else ok "$d"; fi; }

dns_has()  { dig +short "@$SRV_IP" "$1" | grep -qx "$2"; }
ptr_is()   { dig +short "@$SRV_IP" -x "$1" | grep -qx "$2"; }
tcp_open() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2"; }
pass_of()  { local v; v="SMB_PASS_$(echo "$1" | tr 'a-z-' 'A-Z_')"; echo "${!v:-}"; }
smb_ls()   { PASSWD="$(pass_of "$1")" smbclient "//${3:-srv.glsi.lan}/$2" -U "$1" -c ls; }

echo "=== DHCP ==="
check "cli-linux a reçu l'adresse réservée $CLI_IP" bash -c "ip -4 -o addr show | grep -q ' $CLI_IP/'"

echo "=== DNS (direct, alias, inverse) ==="
check "srv.glsi.lan -> $SRV_IP"        dns_has srv.glsi.lan "$SRV_IP"
check "pc-win.glsi.lan -> 192.168.56.1" dns_has pc-win.glsi.lan 192.168.56.1
check "cli-linux.glsi.lan -> $CLI_IP"  dns_has cli-linux.glsi.lan "$CLI_IP"
check "alias fichiers -> srv"          dns_has fichiers.glsi.lan "srv.glsi.lan."
check "alias bureau -> srv"            dns_has bureau.glsi.lan "srv.glsi.lan."
check "PTR $SRV_IP"                    ptr_is "$SRV_IP" "srv.glsi.lan."
check "PTR 192.168.56.1"               ptr_is 192.168.56.1 "pc-win.glsi.lan."
check "PTR $CLI_IP"                    ptr_is "$CLI_IP" "cli-linux.glsi.lan."

echo "=== Ports sur srv ==="
for p in 22 53 445 3389 6080; do check "port $p ouvert" tcp_open "$SRV_IP" "$p"; done
check_not "port 139 fermé (SMB sur 445 uniquement)" tcp_open "$SRV_IP" 139

echo "=== SSH par clé uniquement ==="
check     "connexion par clé" ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$SSH_USER@srv.glsi.lan" true
check_not "mot de passe refusé" ssh -o BatchMode=yes -o ConnectTimeout=5 -o PubkeyAuthentication=no -o PreferredAuthentications=password "$SSH_USER@srv.glsi.lan" true

echo "=== Samba : matrice générée depuis le YAML ==="
check_not "invité refusé sur projets" smbclient "//srv.glsi.lan/projets" -N -c ls
while read -r user share expect; do
  [ -n "$user" ] || continue
  if [ -z "$(pass_of "$user")" ]; then ko "mot de passe de $user introuvable (SMB_PASS_...)"; continue; fi
  if [ "$expect" = "ok" ]; then
    check "$user -> $share autorisé" smb_ls "$user" "$share"
  else
    check_not "$user -> $share refusé" smb_ls "$user" "$share"
  fi
done < <(python3 "$HERE/matrice_from_yaml.py" "$SPEC")
check "dg -> direction via l'alias bureau.glsi.lan" smb_ls dg direction bureau.glsi.lan

echo "=== Samba : protocole et chiffrement ==="
check_not "SMB2 refusé (server min protocol = SMB3)" env PASSWD="$(pass_of dg)" smbclient //srv.glsi.lan/projets -U dg -m SMB2 -c ls
check     "accès chiffré (-e) accepté sur direction" env PASSWD="$(pass_of dg)" smbclient -e //srv.glsi.lan/direction -U dg -c ls

echo "=== Partage Windows monté en permanence ==="
check "entrée fstab pour //pc-win.glsi.lan/Direction" grep -q 'pc-win.glsi.lan/Direction' /etc/fstab
check "partage monté sur /mnt/win-direction"          findmnt -t cifs /mnt/win-direction

echo
echo "=== Résultat : $PASS réussis / $FAIL échecs ==="
[ "$FAIL" -eq 0 ]
