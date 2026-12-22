#!/bin/sh
# Run after changing anything that reads or writes the data, before installing.
# 1. Code: the AUPP API's tests.
# 2. The real data, read-only: scripts/check-db.py on every space.
# 3. A copy of the real data opened by the current server (its migrations and
#    what every space gets), checked again, with the balances compared. The
#    real files are never written.
#
# Only the data, after editing it by hand: check-data.sh --db
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
dados="$HOME/.local/share/aupp-api"
support="$HOME/.local/share/app.aupp"

if [ "${1:-}" != "--db" ]; then
  echo "== Testes do servidor"
  log=$(mktemp)
  if (cd server/api && cargo test -q) > "$log" 2>&1; then
    grep "test result" "$log" | head -1
    rm -f "$log"
  else
    tail -40 "$log"
    echo "FAILED: testes do servidor (log inteiro em $log)"
    exit 1
  fi
fi

[ -d "$dados/bancos" ] || { echo "Sem bancos reais aqui: nada mais a conferir."; exit 0; }

# The home space keeps the baseline; the others are checked without one.
check() {
  if [ "$(basename "$1")" = eu.db ] && [ "${2:-}" != --no-baseline ]; then
    python3 scripts/check-db.py --db "$1" --support "$support"
  else
    python3 scripts/check-db.py --db "$1" --support "$support" --no-baseline
  fi
}

echo "== Dados reais"
# The family's space (global) holds no money: nothing to check there.
for db in "$dados"/bancos/*.db; do
  [ "$(basename "$db")" = global.db ] && continue
  echo "-- $(basename "$db" .db)"
  check "$db"
done

[ "${1:-}" = "--db" ] && exit 0

echo "== Cópia dos dados reais, aberta pelo servidor atual"
copy=$(mktemp -d)
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$copy"' EXIT
mkdir "$copy/bancos" "$copy/segredos"
for db in "$dados"/bancos/*.db; do
  sqlite3 "file:$db?mode=ro" ".backup '$copy/bancos/$(basename "$db")'"
done
# Every wallet's balance in every space, and the records of all of them.
balances() {
  for db in "$1"/*.db; do
    sqlite3 "file:$db?mode=ro" "SELECT '$(basename "$db" .db)', w.name, round(COALESCE(w.initial_amount,0)
      + COALESCE((SELECT SUM(value) FROM records r WHERE r.wallet_id=w.id),0)
      + COALESCE((SELECT SUM(ABS(value)) FROM records r WHERE r.transfer_wallet_id=w.id),0), 6)
      FROM wallets w ORDER BY w.id;"
  done | sort
  total=0
  for db in "$1"/*.db; do
    total=$((total + $(sqlite3 "file:$db?mode=ro" "SELECT COUNT(*) FROM records;")))
  done
  echo "records $total"
}
schema() { sqlite3 "file:$1/eu.db?mode=ro" "PRAGMA user_version;"; }
balances "$copy/bancos" > "$copy/before.txt"
schema_before=$(schema "$copy/bancos")

cargo build -q --manifest-path server/api/Cargo.toml
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
# No keys: the scheduler never reaches the Dinzo nor the Worker from here.
AUPP_DADOS="$copy" AUPP_SEGREDOS="$copy/segredos" AUPP_PORTA="$port" RUST_LOG=warn \
  server/api/target/debug/aupp-api > "$copy/server.log" 2>&1 &
pid=$!
for _ in $(seq 100); do
  curl -sf "http://127.0.0.1:$port/v1/health" > /dev/null 2>&1 && break
  kill -0 "$pid" 2>/dev/null || { cat "$copy/server.log"; echo "FAILED: o servidor não abriu a cópia"; exit 1; }
  sleep 0.1
done
kill "$pid"
wait "$pid" 2>/dev/null || true
pid=

balances "$copy/bancos" > "$copy/after.txt"
schema_after=$(schema "$copy/bancos")
if [ "$schema_before" = "$schema_after" ]; then
  if ! diff "$copy/before.txt" "$copy/after.txt"; then
    echo "FAILED: abrir com o código atual mudou os saldos acima (< antes, > depois)"
    exit 1
  fi
else
  # A new schema may drop wallets and records, but a wallet that stays keeps
  # its balance.
  echo "  Esquema $schema_before -> $schema_after"
  changed=$(grep '|' "$copy/before.txt" | while IFS='|' read -r space name value; do
    grep -F "$space|$name|" "$copy/after.txt" | grep -qvF "|$value" && echo "$space $name: $value" || true
  done)
  if [ -n "$changed" ]; then
    echo "FAILED: o esquema novo mudou estes saldos:"
    echo "$changed"
    grep '|' "$copy/after.txt"
    exit 1
  fi
fi
for db in "$copy"/bancos/*.db; do
  [ "$(basename "$db")" = global.db ] && continue
  echo "-- $(basename "$db" .db)"
  check "$db" --no-baseline
done
echo "OK: código e dados"
