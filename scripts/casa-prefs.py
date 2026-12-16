#!/usr/bin/env python3
"""Na virada para o servidor de casa: copia as preferências que vão com a pessoa (PortablePrefs) das preferências
deste computador (shared_preferences.json do app) para a space_prefs do banco de casa. Não sobrescreve o que o banco
já tem. Uso: scripts/casa-prefs.py <shared_preferences.json> <banco de casa .db>"""
import json
import sqlite3
import sys

# Os nomes de PreferencesKeys (lib/settings/constants/preferences-keys.dart) das chaves do PortablePrefs.
CHAVES = ["dinzoConfig", "dailyBanks", "dailyProducts", "empresas", "pessoas", "assetNotes", "portfolioDiagram",
          "disguiseEnabled", "dinzoCompletoMes"]

prefs_path, banco_path = sys.argv[1], sys.argv[2]
prefs = json.load(open(prefs_path))
banco = sqlite3.connect(banco_path)
copiadas = []
for chave in CHAVES:
    valor = prefs.get(f"flutter.{chave}")
    if valor is None:
        continue
    texto = ("true" if valor else "false") if isinstance(valor, bool) else str(valor)
    if banco.execute("INSERT OR IGNORE INTO space_prefs (key, value) VALUES (?, ?)", (chave, texto)).rowcount:
        copiadas.append(chave)
banco.commit()
print(f"{len(copiadas)} copiadas: {', '.join(copiadas) or 'nenhuma'}")
