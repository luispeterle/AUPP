#!/usr/bin/env python3
"""O vigia: a cada 5 min (timer aupp-vigia, scripts/install-vigia.sh) confere se os serviços do PC respondem e avisa
pelo ntfy quando um cai (2 falhas seguidas, para não avisar de um reinício) e quando volta.

Roda no PC, fora dos contêineres: pega um serviço que morreu, mas não o PC desligado (aí ninguém avisa). Sai pela
internet de casa: o ntfy.sh grátis conta o limite por IP, e o da Cloudflare (Worker) já chega esgotado.

`vigia.json` nos segredos (`AUPP_SEGREDOS`, padrão ~/.config/aupp/segredos): `{"para": "<usuário do ntfy.json>",
"alvos": {"nome": "https://..."}}`. Vivo = respondeu com status abaixo de 500. O que já avisou fica em
~/.local/state/aupp/vigia.json.
"""

import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

FALHAS = 2
ESPERA_S = 15
SEGREDOS = Path(os.environ.get("AUPP_SEGREDOS", Path.home() / ".config/aupp/segredos"))
ESTADO = Path.home() / ".local/state/aupp/vigia.json"
# O "Python-urllib" de sempre leva 403 da Cloudflare, e 403 contaria como vivo.
AGENTE = {"User-Agent": "aupp-vigia/1"}


def vivo(status):
    return status is not None and status < 500


def lista(nomes):
    return nomes[0] if len(nomes) == 1 else f"{', '.join(nomes[:-1])} e {nomes[-1]}"


def passo(estado, vivos):
    """O estado novo e os avisos, de {nome: vivo} desta volta."""
    falhas = {n: f for n, f in estado["falhas"].items() if n in vivos}
    avisados = [n for n in estado["avisados"] if n in vivos]
    cairam, voltaram = [], []
    for nome, ok in vivos.items():
        if ok:
            falhas.pop(nome, None)
            if nome in avisados:
                avisados.remove(nome)
                voltaram.append(nome)
        else:
            falhas[nome] = falhas.get(nome, 0) + 1
            if falhas[nome] >= FALHAS and nome not in avisados:
                avisados.append(nome)
                cairam.append(nome)
    avisos = []
    if cairam:
        avisos.append(f"{lista(cairam)} fora do ar")
    if voltaram:
        avisos.append(f"{lista(voltaram)} {'voltou' if len(voltaram) == 1 else 'voltaram'}")
    return {"falhas": falhas, "avisados": sorted(avisados)}, avisos


def guardar(antes, depois, saiu_tudo):
    """Com um aviso que não saiu, o avisado fica como antes e a próxima volta avisa de novo."""
    return depois if saiu_tudo else {"falhas": depois["falhas"], "avisados": antes["avisados"]}


def status_de(url):
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=AGENTE, method="GET"), timeout=ESPERA_S) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except (urllib.error.URLError, OSError):
        return None


def avisar(url, texto):
    tags = "white_check_mark" if "volt" in texto else "rotating_light"
    r = urllib.request.Request(url, data=texto.encode(), headers={**AGENTE, "Title": "Vigia", "Tags": tags}, method="POST")
    with urllib.request.urlopen(r, timeout=ESPERA_S):
        pass


def main():
    try:
        config = json.loads((SEGREDOS / "vigia.json").read_text())
        ntfy = json.loads((SEGREDOS / "ntfy.json").read_text())[config["para"]]
    except (OSError, KeyError, ValueError) as e:
        print(f"vigia: sem configuração ({e})", file=sys.stderr)
        return 0
    try:
        antes = json.loads(ESTADO.read_text())
    except (OSError, ValueError):
        antes = {"falhas": {}, "avisados": []}
    depois, avisos = passo(antes, {n: vivo(status_de(u)) for n, u in config["alvos"].items()})
    saiu_tudo = True
    for a in avisos:
        try:
            avisar(ntfy, a)
            print(f"vigia: {a}")
        except (urllib.error.URLError, OSError) as e:
            print(f"vigia: aviso não saiu ({a}): {e}", file=sys.stderr)
            saiu_tudo = False
    ESTADO.parent.mkdir(parents=True, exist_ok=True)
    ESTADO.write_text(json.dumps(guardar(antes, depois, saiu_tudo)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
