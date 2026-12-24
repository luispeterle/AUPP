#!/bin/sh
# Gera a imagem do AUPP API (server/api/podman/Containerfile), instala as unidades do Podman sem root
# (server/api/podman/ em ~/.config/containers/systemd/) e reinicia o servidor. Não toca nos bancos
# (~/.local/share/aupp-api/bancos): a primeira cópia deles é à mão (docs/AUPP-API.md).
#   scripts/api-install.sh                imagem, unidades e reinício
#   scripts/api-install.sh --so-instalar  imagem e unidades, sem reiniciar
set -eu
# Fora de uma sessão gráfica (ssh, outro shell) o systemd do usuário precisa destes dois.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
cd "$(dirname "$0")/../server/api"
VERSAO=$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)
podman build -t "localhost/aupp-api:$VERSAO" -t localhost/aupp-api:atual -f podman/Containerfile .
D="$HOME/.config/containers/systemd"
# Numa máquina nova a pasta dos dados ainda não existe, e o Podman não monta pasta que não existe.
mkdir -p "$D" "$HOME/.local/share/aupp-api"
cp podman/aupp.network podman/aupp-api.container podman/aupp-tunel.container "$D/"
systemctl --user daemon-reload
[ "${1:-}" = --so-instalar ] && exit 0
systemctl --user restart aupp-api
systemctl --user start aupp-tunel
for _ in $(seq 30); do
  sleep 1
  curl -fsS http://127.0.0.1:7450/v1/health >/dev/null 2>&1 && { echo "AUPP API $VERSAO no ar (127.0.0.1:7450)"; exit 0; }
done
echo "AUPP API não respondeu em 30 s (journalctl --user -u aupp-api)"; exit 1
