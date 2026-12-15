#!/usr/bin/env bash
# Provisionnement idempotent de srv (Ubuntu). Usage : sudo bash scripts/deploy-srv.sh
# Variables : IFACE_HO (défaut enp0s8), TARGET_USER (défaut : l'utilisateur qui lance sudo), ENABLE_UFW=1
set -euo pipefail
[ "$EUID" -eq 0 ] || { echo "Lancer avec sudo"; exit 1; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IFACE_HO="${IFACE_HO:-enp0s8}"
TARGET_USER="${TARGET_USER:-${SUDO_USER:-ehiwinter}}"
ENABLE_UFW="${ENABLE_UFW:-0}"
log() { echo; echo "=== $* ==="; }

log "Paquets"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y kea-dhcp4-server bind9 bind9-utils bind9-dnsutils openssh-server \
  xrdp xfce4 dbus-x11 tigervnc-standalone-server novnc websockify \
  samba smbclient python3-yaml tcpdump ufw

log "Réseau (netplan)"
install -m 600 "$REPO/config/netplan/99-kea-intnet.yaml" /etc/netplan/99-kea-intnet.yaml
netplan apply

log "DHCP (Kea) : écoute uniquement sur $IFACE_HO"
install -m 644 "$REPO/config/kea/kea-dhcp4.conf" /etc/kea/kea-dhcp4.conf
kea-dhcp4 -t /etc/kea/kea-dhcp4.conf
systemctl enable kea-dhcp4-server
systemctl restart kea-dhcp4-server

log "DNS (BIND9)"
install -d -m 755 /etc/bind/zones
install -m 644 "$REPO/config/bind/named.conf.options" /etc/bind/named.conf.options
install -m 644 "$REPO/config/bind/named.conf.local" /etc/bind/named.conf.local
install -m 644 "$REPO/config/bind/zones/db.glsi.lan" /etc/bind/zones/db.glsi.lan
install -m 644 "$REPO/config/bind/zones/db.192.168.56" /etc/bind/zones/db.192.168.56
chown -R root:bind /etc/bind/zones
named-checkconf
named-checkzone glsi.lan /etc/bind/zones/db.glsi.lan
named-checkzone 56.168.192.in-addr.arpa /etc/bind/zones/db.192.168.56
systemctl enable named
systemctl restart named

log "SSH par clé uniquement"
if [ -s "/home/$TARGET_USER/.ssh/authorized_keys" ]; then
  install -m 644 "$REPO/config/ssh/10-glsi.conf" /etc/ssh/sshd_config.d/10-glsi.conf
  sshd -t
  systemctl reload ssh
else
  echo "ATTENTION : aucune clé dans /home/$TARGET_USER/.ssh/authorized_keys"
  echo "            -> durcissement SSH NON appliqué (protection anti-verrouillage)."
fi

log "XRDP"
usermod -aG ssl-cert xrdp
echo "xfce4-session" > "/home/$TARGET_USER/.xsession"
chown "$TARGET_USER:" "/home/$TARGET_USER/.xsession"
systemctl enable xrdp
systemctl restart xrdp

log "TigerVNC + noVNC"
install -m 644 "$REPO/config/systemd/novnc-websockify.service" /etc/systemd/system/novnc-websockify.service
sed "s/__USER__/$TARGET_USER/g" "$REPO/config/systemd/vncserver-glsi.service" > /etc/systemd/system/vncserver-glsi.service
systemctl daemon-reload
systemctl enable --now novnc-websockify
if [ -f "/home/$TARGET_USER/.config/tigervnc/passwd" ]; then
  systemctl enable vncserver-glsi
  systemctl restart vncserver-glsi
else
  echo "Mot de passe VNC absent : exécuter 'vncpasswd' en tant que $TARGET_USER puis relancer ce script."
fi

log "Samba (matrice YAML)"
if [ -f /etc/glsi/secrets.env ]; then
  python3 "$REPO/scripts/provision-samba.py"
else
  echo "/etc/glsi/secrets.env absent : Samba non provisionné (voir README, section Secrets)."
fi

if [ "$ENABLE_UFW" = "1" ]; then
  log "Pare-feu UFW"
  ufw default deny incoming
  ufw default allow outgoing
  ufw allow 22/tcp                                   # SSH (aussi via ZeroTier pour le travail à distance)
  ufw allow in on "$IFACE_HO" to any port 53
  ufw allow in on "$IFACE_HO" to any port 67 proto udp
  ufw allow in on "$IFACE_HO" to any port 445 proto tcp
  ufw allow in on "$IFACE_HO" to any port 3389 proto tcp
  ufw allow in on "$IFACE_HO" to any port 6080 proto tcp
  ufw --force enable
fi

log "Terminé"
ss -tulnp | grep -E ':(53|67|22|445|3389|6080|5902)\b' || true
