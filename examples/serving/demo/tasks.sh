#!/usr/bin/env bash
# Small coding tasks on one small repository: task 1 is the demo, 1 to 4 the model bake-off.
#   tasks.sh new <1-4> <new directory>     a fresh copy of the repository; prints the prompt
#   tasks.sh check <1-4> <directory>       exit 0 if the task is done
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cmd=${1:?new or check}; n=${2:?task number}; dir=${3:?directory}

prompt() {
  case $n in
    1) echo "A test fails. Find the cause, fix the code and run the tests again. Do not change the tests." ;;
    2) echo "Add a --currency option to the command line, default EUR. The total line must end with the currency code, for example 'TOTAL 12.00 EUR'. Add a test for it and run all the tests." ;;
    3) echo "Rename the function line_total to price_line everywhere, tests included, and run the tests." ;;
    4) echo "The service fails at start. Read logs/app.log, find the cause and fix config/shop.json with the smallest change. Do not lower the pool below 20 connections." ;;
    *) echo "unknown task $n" >&2; exit 2 ;;
  esac
}

fix_pricing() { sed -i 's/quantity > BULK_FROM/quantity >= BULK_FROM/' shop/pricing.py; }

case $cmd in
  new)
    prompt >/dev/null
    [ ! -e "$dir" ] || { echo "$dir exists: give a new directory" >&2; exit 2; }
    cp -R "$here/repo" "$dir"; cd "$dir"
    [ "$n" = 1 ] || fix_pricing
    if [ "$n" = 4 ]; then
      mkdir logs
      for i in $(seq 1 300); do
        t=$(printf '2026-01-01T00:%02d:%02dZ' $((i / 60)) $((i % 60)))
        if [ "$i" = 187 ]; then
          echo "$t ERROR db: pool of 40 refused: server allows database_max_connections=20"
        elif [ "$i" -gt 187 ] && [ $((i % 9)) = 0 ]; then
          echo "$t ERROR http: worker $((i % 4)) not ready: no database connection"
        else echo "$t INFO http: probe $i ok"; fi
      done > logs/app.log
    fi
    git init -q -b main && git add -A
    git -c user.name=demo -c user.email=demo@example.invalid commit -qm "start"
    prompt ;;
  check)
    cd "$dir"
    [ "$n" = 4 ] || python3 -m unittest -q
    case $n in
      1) git diff --quiet HEAD -- tests || { echo "the tests were changed"; exit 1; } ;;
      2) echo '[["pen", 200, 1]]' > .order.json
         grep -qx 'TOTAL 2.00 EUR' < <(python3 -m shop.cli .order.json)
         grep -qx 'TOTAL 2.00 USD' < <(python3 -m shop.cli --currency USD .order.json) ;;
      3) if grep -rn line_total --include='*.py' .; then echo "the old name is left"; exit 1; fi
         grep -rq 'def price_line' shop ;;
      4) python3 - <<'P'
import json
c = json.load(open("config/shop.json"))
assert c["database_pool"] == 20 and c["database_max_connections"] == 20, c
assert (c["currency"], c["listen"], c["workers"], c["request_timeout_seconds"]) == ("EUR", "0.0.0.0:8080", 4, 30), c
P
      ;;
      *) echo "unknown task $n" >&2; exit 2 ;;
    esac
    echo "task $n: done" ;;
  *) echo "new or check" >&2; exit 2 ;;
esac
