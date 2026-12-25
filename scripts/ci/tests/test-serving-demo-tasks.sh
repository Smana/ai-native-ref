#!/usr/bin/env bash
# Every demo task fails before its fix and passes after it.
set -uo pipefail
T="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)/examples/serving/demo/tasks.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
rc=0
fix() {
  case $1 in
    1) sed -i 's/quantity > BULK_FROM/quantity >= BULK_FROM/' shop/pricing.py ;;
    2) sed -i -e 's/    args = parser/    parser.add_argument("--currency", default="EUR")\n    args = parser/' \
         -e 's/ \/ 100:.2f}")/ \/ 100:.2f} {args.currency}")/' shop/cli.py ;;
    3) grep -rl line_total --include='*.py' . | xargs sed -i 's/line_total/price_line/g' ;;
    4) sed -i 's/"database_pool": 40/"database_pool": 20/' config/shop.json ;;
  esac
}
for n in 1 2 3 4; do
  "$T" new "$n" "$tmp/$n" >/dev/null || { echo "FAIL  task $n: new"; rc=1; continue; }
  if "$T" check "$n" "$tmp/$n" >/dev/null 2>&1; then echo "FAIL  task $n passes before any work"; rc=1; fi
  (cd "$tmp/$n" && fix "$n")
  if "$T" check "$n" "$tmp/$n" >/dev/null 2>&1; then echo "ok    task $n"; else echo "FAIL  task $n: its fix is refused"; rc=1; fi
done
exit $rc
