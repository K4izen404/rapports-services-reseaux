#!/usr/bin/env bash
# Preuve du chiffrement SMB3 (tcpdump avant/après), à lancer sur srv : sudo bash scripts/preuve-chiffrement.sh
# Le client (cli-linux) exécute les commandes affichées. Faire une capture d'écran de chaque résultat.
set -euo pipefail
[ "$EUID" -eq 0 ] || exec sudo -E bash "$0" "$@"

IFACE="${IFACE:-enp0s8}"
MARK="CONFIDENTIEL_SMARTTECH"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

run_case() {
  local mode="$1" pcap="/tmp/smb-$1.pcap" opt=""
  [ "$mode" = "desired" ] && opt=" --option='client smb encrypt=off'"
  python3 "$HERE/provision-samba.py" --override-encrypt "direction=$mode" >/dev/null
  echo; echo "################ CAS : server smb encrypt = $mode (partage direction) ################"
  tcpdump -i "$IFACE" -nn -s 0 -U -w "$pcap" 'tcp port 445' 2>/dev/null &
  local tpid=$!
  sleep 2
  echo "Sur cli-linux, lancer :"
  echo "    echo $MARK > /tmp/note.txt"
  echo "    read -rs -p 'mot de passe dg : ' PASSWD; export PASSWD"
  echo "    smbclient //srv.glsi.lan/direction -U dg$opt -c 'put /tmp/note.txt note-$mode.txt; !sleep 25'"
  read -rp "Quand la commande 'sleep' tourne, appuyer sur Entrée ici (affiche smbstatus)... " _
  smbstatus -b || true
  read -rp "Appuyer sur Entrée quand la commande client est terminée... " _
  kill "$tpid"; wait "$tpid" 2>/dev/null || true
  echo "--- strings $pcap | grep $MARK"
  if strings "$pcap" | grep -q "$MARK"; then
    echo "RÉSULTAT [$mode] : la chaîne $MARK est visible EN CLAIR dans la capture"
  else
    echo "RÉSULTAT [$mode] : la chaîne $MARK est ABSENTE de la capture (trafic chiffré)"
  fi
}

run_case desired
run_case required
python3 "$HERE/provision-samba.py"      # rétablit la matrice d'origine (direction = required)
echo; echo "Matrice rétablie."
