#!/usr/bin/env python3
"""Affiche la matrice de tests attendue, générée depuis le YAML : lignes "<utilisateur> <partage> ok|deny"."""
import sys
from pathlib import Path

import yaml

spec = yaml.safe_load(Path(sys.argv[1]).read_text(encoding="utf-8"))
users = spec.get("utilisateurs", [])
partages = spec.get("partages", {})

for user in users:
    for nom, cfg in partages.items():
        if nom == "homes":
            continue
        droits = cfg.get("droits", {})
        acces = any(droits.get(g, "none") != "none" for g in user.get("groupes", []))
        print(f"{user['nom']} {nom} {'ok' if acces else 'deny'}")
    # partage "homes" : visible sous le nom de l'utilisateur, privé
    for other in users:
        print(f"{user['nom']} {other['nom']} {'ok' if other['nom'] == user['nom'] else 'deny'}")
