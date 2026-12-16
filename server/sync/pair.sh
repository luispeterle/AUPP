#!/bin/sh
# QR that sets up a device for the sync server (Configurações → Sincronização
# → Servidor → Ler QR): the address, that device's token and the space key.
# Secrets never go on a command line (other processes can read those): they
# travel through stdin. The QR goes to $XDG_RUNTIME_DIR (memory only, not
# synced): scan it and it is gone at logout. The space key is made the first
# time (32 random bytes, base32) into private/; keep it in a password
# manager too: without it nobody, you included, reads the server's files.
#   server/sync/pair.sh <aparelho> [espaço]     e.g. pair.sh celular eu
set -eu
cd "$(dirname "$0")/../.."
device="$1"
space="${2:-eu}"
umask 077
key_file="private/sync_key_${space}.txt"
if [ ! -s "$key_file" ]; then
  python3 -I -c "import base64,secrets;print(base64.b32encode(secrets.token_bytes(32)).decode().rstrip('='))" > "$key_file"
fi
out="${XDG_RUNTIME_DIR:-/tmp}/aupp-qr-${device}.png"
python3 -I - "$device" "$key_file" <<'PY' | qrencode -s 8 -o "$out"
import pathlib, re, sys, urllib.parse as u
device, key_file = sys.argv[1], sys.argv[2]
env = pathlib.Path('private/sync.env').read_text()
host = re.search(r'^SYNC_HOST="?([^"\n]+)"?', env, re.M).group(1)
token = next(l.split('=', 1)[1].split()[0]
             for l in pathlib.Path('private/sync_tokens.txt').read_text().splitlines()
             if l.startswith(device + '='))
key = pathlib.Path(key_file).read_text().strip()
sys.stdout.write('aupp-sync:1?' + u.urlencode({'u': 'https://' + host, 't': token, 'k': key}))
PY
echo "QR em $out (espaço $space; some ao sair da sessão). Chave em $key_file."
