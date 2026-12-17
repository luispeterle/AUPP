#!/bin/sh
# Release APK. Optional private/build.env sets AUPP_BUILD_ARGS.
set -eu
cd "$(dirname "$0")/.."
scripts/link-private.sh
AUPP_BUILD_ARGS=""
[ -f private/build.env ] && . private/build.env
# Os endereços do AUPP API e do Worker (o extrato com o servidor fora), de private/sync.env.
if [ -f private/sync.env ]; then
  . private/sync.env
  AUPP_BUILD_ARGS="$AUPP_BUILD_ARGS --dart-define=AUPP_API=https://${API_HOST:?} --dart-define=AUPP_SERVER=https://${SYNC_HOST:?}"
fi
# The SEC asks automated clients for a contact (Análise of stocks abroad).
if [ -f private/sec_contact ]; then
  AUPP_BUILD_ARGS="$AUPP_BUILD_ARGS --dart-define=SEC_CONTACT=$(tr -d '[:space:]' < private/sec_contact)"
fi
# shellcheck disable=SC2086
flutter build apk --release $AUPP_BUILD_ARGS
