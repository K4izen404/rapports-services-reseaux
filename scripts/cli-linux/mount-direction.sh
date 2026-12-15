#!/usr/bin/env bash
# Monte en permanence //pc-win.glsi.lan/Direction sur cli-linux (via /etc/fstab). Idempotent.
# Usage : sudo bash scripts/cli-linux/mount-direction.sh
set -euo pipefail
[ "$EUID" -eq 0 ] || { echo "Lancer avec sudo"; exit 1; }

MNT=/mnt/win-direction
CRED=/root/.smbcredentials-win
UID_MNT="${SUDO_UID:-1000}"; GID_MNT="${SUDO_GID:-1000}"

apt-get install -y cifs-utils >/dev/null
mkdir -p "$MNT"

if [ ! -f "$CRED" ]; then
  read -rp "Utilisateur Windows [dg] : " WUSER; WUSER="${WUSER:-dg}"
  read -rsp "Mot de passe de $WUSER : " WPASS; echo
  install -m 600 /dev/null "$CRED"
  printf 'username=%s\npassword=%s\n' "$WUSER" "$WPASS" > "$CRED"
  unset WPASS
fi

LINE="//pc-win.glsi.lan/Direction $MNT cifs credentials=$CRED,vers=3.0,seal,uid=$UID_MNT,gid=$GID_MNT,file_mode=0660,dir_mode=0770,_netdev,nofail 0 0"
grep -qF "//pc-win.glsi.lan/Direction" /etc/fstab || echo "$LINE" >> /etc/fstab

systemctl daemon-reload
mount -a
findmnt -t cifs "$MNT"
df -hT "$MNT"
echo "[OK] Montage permanent configuré (vérifier aussi après un redémarrage)."
