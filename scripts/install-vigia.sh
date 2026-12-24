#!/bin/sh
# Instala o vigia (scripts/vigia.py) num timer do systemd do usuário: a cada 5 min, fora dos contêineres. Os alvos e
# a quem avisar ficam em vigia.json nos segredos (docs/AUPP-API.md, "Avisos no celular").
set -eu
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
root=$(cd "$(dirname "$0")/.." && pwd)
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$units"

cat > "$units/aupp-vigia.service" <<UNIT
[Unit]
Description=AUPP: vigia dos serviços do PC (avisa pelo ntfy)

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 -I "$root/scripts/vigia.py"
UNIT

cat > "$units/aupp-vigia.timer" <<UNIT
[Unit]
Description=AUPP: vigia a cada 5 min

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
UNIT

systemctl --user daemon-reload
systemctl --user enable --now aupp-vigia.timer
systemctl --user list-timers aupp-vigia.timer --no-pager
