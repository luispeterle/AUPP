#!/bin/sh
# Compila o servidor AUPP API, instala em ~/Documents/AuppApi e (re)inicia o serviço. Não toca nos bancos
# (~/.local/share/aupp-api/bancos): a primeira cópia deles é à mão (docs/AUPP-API.md).
set -eu
# Fora de uma sessão gráfica (ssh, outro shell) o systemd do usuário precisa destes dois.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
cd "$(dirname "$0")/.."
cargo build --release --manifest-path server/api/Cargo.toml
mkdir -p "$HOME/Documents/AuppApi" "$HOME/.config/systemd/user"
install -m755 server/api/target/release/aupp-api "$HOME/Documents/AuppApi/aupp-api"
cp server/api/systemd/aupp-api.service server/api/systemd/aupp-api-tunel.service \
  server/api/systemd/aupp-api-bandeja.service "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable aupp-api >/dev/null 2>&1
systemctl --user enable aupp-api-bandeja >/dev/null 2>&1
systemctl --user restart aupp-api
# O ícone só com sessão gráfica (por ssh, sem tela, fica para o próximo login).
[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && systemctl --user restart aupp-api-bandeja || true
# Abrir os bancos leva uns 2 s.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  curl -fsS http://127.0.0.1:7450/v1/health >/dev/null 2>&1 && { echo "AUPP API no ar (127.0.0.1:7450)"; exit 0; }
done
echo "AUPP API não respondeu em 10 s (journalctl --user -u aupp-api)"; exit 1
