#!/bin/sh
# Teste de fumaça da imagem do AUPP API (server/api/podman/Containerfile): o servidor num contêiner com as travas da
# produção (usuário do PC, sistema só de leitura, sem capacidades) e um /dados temporário. Confere o /v1/health, as
# capacidades zeradas, que não enxerga /home, que o arquivo novo em /dados é do usuário do PC e o fuso de São Paulo.
# Sai com "ok" ou "FALHA <qual>".
IMG=${IMG:-localhost/aupp-api:atual}
PORTA=${PORTA:-7451}
NOME=aupp-fumaca
TEMP=$(mktemp -d)
fechar() { podman rm -f -t 0 $NOME >/dev/null 2>&1; podman unshare rm -rf "$TEMP"; }
falha() { echo "FALHA $1"; fechar; exit 1; }

podman image exists "$IMG" || falha imagem
podman run -d --name $NOME --userns=keep-id --user "$(id -u):$(id -g)" --read-only --cap-drop=ALL \
    --security-opt=no-new-privileges --tmpfs /tmp -v "$TEMP:/dados" -p 127.0.0.1:$PORTA:7450 "$IMG" >/dev/null ||
    falha subir

ok=
for _ in $(seq 30); do
    curl -fsS http://127.0.0.1:$PORTA/v1/health >/dev/null 2>&1 && { ok=1; break; }
    sleep 1
done
[ -n "$ok" ] || { podman logs $NOME 2>&1 | tail -5; falha health; }

podman exec $NOME grep -q '^CapEff:[[:space:]]*0000000000000000$' /proc/1/status || falha capacidades
[ -z "$(podman exec $NOME ls -A /home)" ] || falha "enxerga /home"
novo=$(find "$TEMP" -mindepth 1 | head -1)
[ -n "$novo" ] || falha "nada criado em /dados"
[ "$(stat -c %U "$novo")" = "$(id -un)" ] || falha "dono de $novo: $(stat -c %U "$novo")"
[ "$(podman exec $NOME date +%H:%M)" = "$(date +%H:%M)" ] || falha "fuso: $(podman exec $NOME date +%H:%M) no contêiner"

fechar
echo ok
