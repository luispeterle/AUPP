#!/bin/sh
# Release APK for one person (lib/people/person-build.dart): her Dinzo
# connections, name, documents and API key go into the app, which is hers
# alone from the first start. Reads private/pessoa.env; writes
# build/app/outputs/flutter-apk/aupp-pessoa.apk.
set -eu
cd "$(dirname "$0")/.."
env_file=private/pessoa.env
[ -f "$env_file" ] || { echo "Falta $env_file"; exit 1; }
CONEXOES=""; NOME=""; DOCUMENTOS=""; CHAVE_ARQUIVO=""
. "$env_file"
[ -n "$CONEXOES" ] || { echo "CONEXOES vazio em $env_file"; exit 1; }
CHAVE=""
[ -n "$CHAVE_ARQUIVO" ] && [ -f "$CHAVE_ARQUIVO" ] && CHAVE=$(tr -d '[:space:]' < "$CHAVE_ARQUIVO")
scripts/link-private.sh
AUPP_BUILD_ARGS=""
[ -f private/build.env ] && . private/build.env
# shellcheck disable=SC2086
flutter build apk --release $AUPP_BUILD_ARGS \
  --dart-define=AUPP_PESSOA_CONEXOES="$CONEXOES" \
  --dart-define=AUPP_PESSOA_NOME="$NOME" \
  --dart-define=AUPP_PESSOA_DOCUMENTOS="$DOCUMENTOS" \
  --dart-define=AUPP_PESSOA_CHAVE="$CHAVE"
cp build/app/outputs/flutter-apk/app-release.apk build/app/outputs/flutter-apk/aupp-pessoa.apk
echo "APK dela: build/app/outputs/flutter-apk/aupp-pessoa.apk"
