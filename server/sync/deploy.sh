#!/bin/sh
# Publishes the sync Worker and, with WEB_HOST, the web app, on the owner's
# domains, read from private/sync.env (they carry the owner's name: never in
# git).
#
# The web app's files are public (anyone can download them): they are built
# from a clean checkout of HEAD, without private/ and its extensions, and
# carry only the address of the server. Never a token, key or name.
set -eu
cd "$(dirname "$0")"
. ../../private/sync.env
[ -n "${SYNC_HOST:-}" ] || { echo "SYNC_HOST vazio em private/sync.env"; exit 1; }

# The Worker is Rust (src/lib.rs): built first, into build/.
./build.sh

if [ -z "${WEB_HOST:-}" ]; then
  npx wrangler deploy --domain "$SYNC_HOST"
  exit 0
fi

work=$(mktemp -d)
trap 'git -C ../.. worktree remove --force "$work/aupp" 2>/dev/null || true; rm -rf "$work"' EXIT
git -C ../.. worktree add --detach "$work/aupp" HEAD >/dev/null
(
  cd "$work/aupp"
  [ ! -e pubspec_overrides.yaml ] || { echo "Cópia limpa com override privado"; exit 1; }
  flutter build web --wasm --release --no-web-resources-cdn \
    --dart-define=AUPP_SERVER="https://$WEB_HOST" \
    --dart-define=AUPP_API="https://${API_HOST:?API_HOST vazio em private/sync.env}"
)
# Nothing private may be in what goes public: the extensions must be the
# public stub of the clean checkout, not the ones in private/.
if ! grep -q '"rootUri": "../packages/private_extensions"' \
    "$work/aupp/.dart_tool/package_config.json"; then
  echo "O build web não usou as extensões públicas: parei"; exit 1
fi
npx wrangler deploy --domain "$SYNC_HOST" --domain "$WEB_HOST" \
  --assets "$work/aupp/build/web" --var "WEB_HOST:$WEB_HOST" --var "API_HOST:$API_HOST"
