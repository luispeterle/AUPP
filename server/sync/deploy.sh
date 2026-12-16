#!/bin/sh
# Publishes the sync Worker on the owner's domain, read from private/sync.env
# (it carries the owner's name: never in git).
set -eu
cd "$(dirname "$0")"
. ../../private/sync.env
[ -n "${SYNC_HOST:-}" ] || { echo "SYNC_HOST vazio em private/sync.env"; exit 1; }
npx wrangler deploy --domain "$SYNC_HOST"
