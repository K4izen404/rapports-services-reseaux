#!/usr/bin/env python3
"""Provisionnement idempotent de Samba à partir de spec/matrice-droits.yaml.

Les mots de passe ne sont JAMAIS dans le dépôt : ils sont lus dans /etc/glsi/secrets.env
(variables SMB_PASS_<NOM>) ou dans l'environnement.
Usage : sudo python3 scripts/provision-samba.py [--override-encrypt direction=desired]
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[1]
SECRETS_FILE = Path("/etc/glsi/secrets.env")


def run(cmd, input_text=None, check=True, quiet=False):
    out = subprocess.DEVNULL if quiet else None
    return subprocess.run(cmd, input=input_text, text=True, check=check, stdout=out)


def succeeds(cmd):
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def load_secrets(path):
    secrets = {}
    if path.is_file():
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            secrets[key.strip()] = value.strip().strip('"').strip("'")
    secrets.update({k: v for k, v in os.environ.items() if k.startswith("SMB_PASS_")})
    return secrets


def secret_name(user):
    return "SMB_PASS_" + re.sub(r"[^A-Za-z0-9]", "_", user).upper()


def build_smb_conf(partages, overrides=None):
    overrides = overrides or {}
    lines = [
        "[global]",
        "   workgroup = GLSI",
        "   server string = Serveur Samba GLSI",
        "   netbios name = SRV",
        "   interfaces = 127.0.0.1 192.168.56.10",
        "   bind interfaces only = yes",
        "   smb ports = 445",
        "   security = user",
        "   map to guest = never",
        "   restrict anonymous = 2",
        "   server min protocol = SMB3",
        "   server signing = required",
        "   idmap config * : backend = tdb",
        "",
    ]
    for nom, cfg in partages.items():
        chiffrement = overrides.get(nom, cfg.get("chiffrement", "desired"))
        droits = cfg.get("droits", {})
        valid = [f"@{g}" for g, d in droits.items() if d != "none"]
        write = [f"@{g}" for g, d in droits.items() if d == "rw"]
        if nom == "homes":
            lines += [
                "[homes]",
                "   comment = Repertoires personnels",
                "   browseable = no",
                "   read only = no",
                "   create mask = 0600",
                "   directory mask = 0700",
                "   valid users = %S",
                f"   server smb encrypt = {chiffrement}",
                "",
            ]
        else:
            lines += [
                f"[{nom}]",
                f"   comment = Partage {nom}",
                f"   path = {cfg['chemin']}",
                f"   force group = {cfg['groupe_proprietaire']}",
                "   create mask = 0660",
                "   directory mask = 02770",
                f"   valid users = {' '.join(valid)}",
                f"   write list = {' '.join(write)}",
                f"   server smb encrypt = {chiffrement}",
                "",
            ]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--spec", default=str(REPO / "spec" / "matrice-droits.yaml"))
    parser.add_argument("--smb-conf", default="/etc/samba/smb.conf")
    parser.add_argument("--secrets", default=str(SECRETS_FILE))
    parser.add_argument("--override-encrypt", action="append", default=[], metavar="PARTAGE=VALEUR",
                        help="force temporairement server smb encrypt (desired|required|off), ex. direction=desired")
    args = parser.parse_args()

    if os.geteuid() != 0:
        sys.exit("À lancer en root : sudo python3 scripts/provision-samba.py")

    overrides = {}
    for item in args.override_encrypt:
        nom, _, val = item.partition("=")
        if val not in ("desired", "required", "off"):
            sys.exit(f"Valeur invalide pour --override-encrypt : {item}")
        overrides[nom] = val

    spec = yaml.safe_load(Path(args.spec).read_text(encoding="utf-8"))
    secrets = load_secrets(Path(args.secrets))

    # 1. Groupes Linux
    for grp in spec.get("groupes", []):
        if not succeeds(["getent", "group", grp]):
            run(["groupadd", grp])
            print(f"[+] Groupe créé : {grp}")
        else:
            print(f"[=] Groupe déjà présent : {grp}")

    # 2. Utilisateurs système + Samba
    for user in spec.get("utilisateurs", []):
        name = user["nom"]
        groups = ",".join(user.get("groupes", []))
        if not succeeds(["id", name]):
            cmd = ["useradd", "-m", "-s", "/bin/bash"] + (["-G", groups] if groups else []) + [name]
            run(cmd)
            print(f"[+] Utilisateur créé : {name}")
        else:
            if groups:
                run(["usermod", "-G", groups, name])
            print(f"[=] Utilisateur déjà présent : {name}")
        pwd = secrets.get(secret_name(name))
        if pwd:
            run(["smbpasswd", "-a", "-s", name], input_text=f"{pwd}\n{pwd}\n", quiet=True)
            run(["smbpasswd", "-e", name], quiet=True)
        elif not succeeds(["pdbedit", "-L", "-u", name]):
            sys.exit(f"Mot de passe manquant pour {name} : définir {secret_name(name)} dans {args.secrets}")

    # 3. Dossiers de partage (propriétaire root:<groupe>, SGID 2770)
    partages = spec.get("partages", {})
    for nom, cfg in partages.items():
        if nom == "homes":
            continue
        os.makedirs(cfg["chemin"], exist_ok=True)
        run(["chown", f"root:{cfg['groupe_proprietaire']}", cfg["chemin"]])
        run(["chmod", "2770", cfg["chemin"]])

    # 4. smb.conf : écriture dans un fichier temporaire, validation, puis remplacement
    conf = build_smb_conf(partages, overrides)
    tmp = args.smb_conf + ".new"
    Path(tmp).write_text(conf + "\n", encoding="utf-8")
    try:
        run(["testparm", "-s", tmp], quiet=True)
    except subprocess.CalledProcessError:
        sys.exit(f"testparm a refusé la configuration (voir {tmp})")
    os.replace(tmp, args.smb_conf)

    # Copie versionnable (sans secret) dans le dépôt
    try:
        dest = REPO / "config" / "samba" / "smb.conf"
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(args.smb_conf, dest)
    except OSError as exc:
        print(f"[!] Copie de smb.conf dans le dépôt impossible : {exc}")

    run(["systemctl", "enable", "smbd"], check=False, quiet=True)
    run(["systemctl", "disable", "--now", "nmbd"], check=False, quiet=True)
    run(["systemctl", "restart", "smbd"])
    print("[OK] Configuration Samba validée et service smbd redémarré.")


if __name__ == "__main__":
    main()
