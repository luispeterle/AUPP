#!/bin/sh
# Compares the real data with everything the Dinzo has, by the app's own
# rules: a full sync planned on a copy, never applied. Prints what differs,
# the Dinzo ids repeated in the data, and the Dinzo money against the
# wallets. Reads the Dinzo (about 70 requests); never writes the real files.
#   scripts/dinzo-audit.sh            the computer's data
#   scripts/dinzo-audit.sh <db>       another space's database (bancos/<espaço>.db)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
database="${1:-$HOME/.local/share/aupp-api/bancos/eu.db}"
support="$HOME/.local/share/app.aupp"
[ -f "$database" ] || { echo "No database at $database"; exit 1; }

copy=$(mktemp -d)
trap 'rm -rf "$copy"' EXIT
mkdir "$copy/aupp"
sqlite3 "file:$database?mode=ro" ".backup '$copy/aupp/movements.db'"
cp "$support/shared_preferences.json" "$copy/"
[ -f "$support/dinzo_investments.json" ] && cp "$support/dinzo_investments.json" "$copy/"

log="$copy/test.log"
if ! AUPP_CHECK_DIR="$copy" flutter test test/tools/dinzo_audit.dart > "$log" 2>&1; then
  tail -30 "$log" | sed 's/\x1b\[[0-9;]*m//g'
  echo "FAILED: the audit did not run"
  exit 1
fi

# The repeats are looked for in the real file (read only): the copy was
# opened with the current code, whose schema already folds them.
python3 -I - "$copy/audit.json" "$database" <<'EOF'
import json, sqlite3, sys
from collections import Counter

audit = json.load(open(sys.argv[1]))
db = sqlite3.connect(f"file:{sys.argv[2]}?mode=ro", uri=True)
print(f"Dinzo: {audit['transactions']} transações; app: {audit['linked_records']} lançamentos ligados")

items = audit['items']
labels = {
    'create': 'Na Dinzo e não no app',
    'remove': 'No app e não na Dinzo (ou agora ignorado)',
    'update': 'Diferente da Dinzo',
    'conflict': 'Diferente da Dinzo e editado aqui',
}
problems = 0
for kind, label in labels.items():
    rows = [i for i in items if i['kind'] == kind]
    if not rows:
        continue
    print(f"\n{label}: {len(rows)}")
    for i in rows:
        problems += 1
        if 'tx' in i:
            sign = -1 if i['tx_type'] == 'DEBIT' else 1
            print(f"  {i['tx_date']} {sign * i['tx_amount']:>10.2f}  {i['tx_desc'][:55]}")
        if 'record' in i:
            print(f"    app: registro {i['record']} {i['record_date']} "
                  f"{i['record_value']:>10.2f}  {i['record_title']}")
        if i.get('skip'):
            print(f"    motivo: {i['skip']}")
        if kind in ('update', 'conflict') and i.get('desired'):
            d = i['desired']
            print(f"    Dinzo diz: {d['date']} {d['value']:>10.2f}  {d['title']}")

skipped = Counter(i['skip'] for i in items if i['kind'] == 'skipped')
print("\nIgnoradas pelas regras do app:",
      ', '.join(f"{k} {v}" for k, v in skipped.most_common()) or 'nenhuma')

repeated = db.execute("""
    SELECT dinzo_id, group_concat(id), count(*) FROM records
    WHERE dinzo_id IS NOT NULL GROUP BY dinzo_id HAVING count(*) > 1
""").fetchall()
if repeated:
    problems += len(repeated)
    print(f"\nMesma transação da Dinzo em mais de um lançamento: {len(repeated)}")
    for dinzo, ids, n in repeated:
        print(f"  {dinzo}: registros {ids}")

b = audit['balances']
print(f"\nDinheiro na Dinzo: {b['money']:.2f} (bancos {b['bank']:.2f} + corretoras "
      f"{b['at_brokers']:.2f} + aplicações {b['parked']:.2f} + a caminho "
      f"{b['in_transit']:.2f} − cartões {b['card_debt']:.2f})")
if audit['to_invest'] is not None:
    gap = audit['to_invest_expected'] - audit['to_invest']
    print(f"Investir: {audit['to_invest']:.2f} no app, {audit['to_invest_expected']:.2f} "
          f"pela Dinzo ({gap:+.2f}; o ajuste do mês acerta na próxima sincronização)")
if b['unknown']:
    print(f"  sem saldo de: {', '.join(b['unknown'])}")

names = {
    'open_bills_total': 'Faturas em aberto',
    'next_bills': 'Faturas dos próximos 30 dias',
    'card_debt': 'Limite usado dos cartões',
    'bank_balance': 'Saldo das contas',
}
print("\nTotais calculados no app × Dinzo:")
for key, t in audit['totais'].items():
    if not t['bate']:
        problems += 1
    mark = 'bate' if t['bate'] else 'NÃO BATE'
    if isinstance(t['dinzo'], (int, float)):
        print(f"  {names[key]}: Dinzo {t['dinzo']:.2f}, app {t['app']:.2f} ({mark})")
    else:
        print(f"  {names[key]}: {mark}")
        if not t['bate']:
            print(f"    Dinzo: {t['dinzo']}\n    app:   {t['app']}")
print(f"\n{'OK: nada diferente' if problems == 0 else f'{problems} item(ns) para olhar'}")
EOF
