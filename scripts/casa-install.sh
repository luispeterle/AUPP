#!/bin/sh
# Compila o servidor de casa, instala em ~/Documents/AuppCasa e (re)inicia o serviço. Não toca nos bancos
# (~/.local/share/aupp-casa/bancos): a primeira cópia deles é à mão (docs/CASA.md).
set -eu
# Fora de uma sessão gráfica (ssh, outro shell) o systemd do usuário precisa destes dois.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
cd "$(dirname "$0")/.."
cargo build --release --manifest-path server/casa/Cargo.toml
mkdir -p "$HOME/Documents/AuppCasa" "$HOME/.config/systemd/user"
install -m755 server/casa/target/release/aupp-casa "$HOME/Documents/AuppCasa/aupp-casa"
cp server/casa/systemd/aupp-casa.service server/casa/systemd/aupp-casa-tunel.service "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable aupp-casa >/dev/null 2>&1
systemctl --user restart aupp-casa
sleep 1
curl -fsS http://127.0.0.1:7450/v1/health >/dev/null && echo "Servidor de casa no ar (127.0.0.1:7450)"
