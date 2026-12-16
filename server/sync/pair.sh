#!/bin/sh
# QR that sets up a device for the sync server (Configurações → Sincronização
# → Servidor → Ler QR): the address, that device's token and the space key.
# Everything comes from private/ and the QR goes there too: it carries
# secrets. The space key is made the first time (32 random bytes, base32).
#   server/sync/pair.sh <aparelho> [espaço]     e.g. pair.sh celular eu
set -eu
cd "$(dirname "$0")/../.."
device="$1"
space="${2:-eu}"
. private/sync.env
umask 077
key_file="private/sync_key_${space}.txt"
if [ ! -s "$key_file" ]; then
  python3 -I -c "import base64,secrets;print(base64.b32encode(secrets.token_bytes(32)).decode().rstrip('='))" > "$key_file"
fi
token=$(grep "^${device}=" private/sync_tokens.txt | cut -d= -f2 | cut -d' ' -f1)
[ -n "$token" ] || { echo "Sem token para '$device' em private/sync_tokens.txt"; exit 1; }
text=$(python3 -I -c "import sys,urllib.parse as u;print('aupp-sync:1?'+u.urlencode({'u':'https://'+sys.argv[1],'t':sys.argv[2],'k':sys.argv[3]}))" "$SYNC_HOST" "$token" "$(cat "$key_file")")
qrencode -s 8 -o "private/qr-sync-${device}.png" "$text"
echo "QR em private/qr-sync-${device}.png (espaço $space). Chave em $key_file."
