#!/usr/bin/env bash
# requires: jq
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/scripts/ops/k8s/agent-ratelimit-store-outage.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat >"$TMP/bin/kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$FAKE_LOG.commands"
case "$*" in
  "config current-context") printf '%s\n' gke_test_gcp-0 ;;
  "get agentruns.maku.ogenki.io -n agents -o json"|"get pods -n agents -o json") printf '%s\n' '{"items":[]}' ;;
  "get serviceaccount -n agents agent-ratelimit-outage-probe"|"get cnp -n agent-gateway agent-ratelimit-store-outage-probe") exit 1 ;;
  "create serviceaccount "*) ;;
  "create token "*) printf '%s\n' fake-token ;;
  "port-forward "*) exec sleep 60 ;;
  "apply -f -") cat >"$FAKE_LOG.policy" ;;
  "wait "*) ;;
  "delete cnp "*) printf '%s\n' deleted >"$FAKE_LOG.deleted" ;;
  "delete serviceaccount "*) printf '%s\n' deleted >"$FAKE_LOG.probe_deleted" ;;
  *) echo "unexpected kubectl invocation: $*" >&2; exit 2 ;;
esac
SH
cat >"$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$FAKE_LOG.curl"
case "$*" in
  *"/mcp"*) printf '%s\n' 401 ;;
  *"/v1/chat/completions"*)
    n=0; [ ! -f "$FAKE_LOG.calls" ] || n="$(cat "$FAKE_LOG.calls")"
    n=$((n + 1)); printf '%s\n' "$n" >"$FAKE_LOG.calls"
    if [ "${FAKE_FAIL_CALL:-0}" = "$n" ]; then exit 22; fi
    printf '200 0.%s\n' "$n"
    ;;
  *) echo "unexpected curl invocation: $*" >&2; exit 2 ;;
esac
SH
chmod +x "$TMP/bin/kubectl" "$TMP/bin/curl"

mkdir "$TMP/normal"
: >"$TMP/normal.commands"
env PATH="$TMP/bin:$PATH" FAKE_LOG="$TMP/normal" OUTAGE_SETTLE_SECONDS=0 \
  AGENT_RATELIMIT_OUTAGE_CONFIRM=gke_test_gcp-0 "$SCRIPT" >"$TMP/normal.out" 2>&1
[ "$(cat "$TMP/normal.calls")" = 3 ]
grep -q '^baseline http=200 ' "$TMP/normal.out"
grep -q '^store_outage http=200 ' "$TMP/normal.out"
grep -q '^restored http=200 ' "$TMP/normal.out"
grep -q '^  egressDeny:' "$TMP/normal.policy"
! grep -q '^  egress:' "$TMP/normal.policy"
grep -q 'app.kubernetes.io/instance: xplane-agent-ratelimit-valkey' "$TMP/normal.policy"
grep -q 'port: "6379"' "$TMP/normal.policy"
[ "$(cat "$TMP/normal.deleted")" = deleted ]
[ "$(cat "$TMP/normal.probe_deleted")" = deleted ]
! grep -q fake-token "$TMP/normal.curl"

mkdir "$TMP/failure"
: >"$TMP/failure.commands"
if env PATH="$TMP/bin:$PATH" FAKE_LOG="$TMP/failure" FAKE_FAIL_CALL=2 OUTAGE_SETTLE_SECONDS=0 \
  AGENT_RATELIMIT_OUTAGE_CONFIRM=gke_test_gcp-0 "$SCRIPT" >"$TMP/failure.out" 2>&1; then
  echo "the failed outage call unexpectedly passed" >&2
  exit 1
fi
[ "$(cat "$TMP/failure.deleted")" = deleted ]
[ "$(cat "$TMP/failure.probe_deleted")" = deleted ]

if env PATH="$TMP/bin:$PATH" FAKE_LOG="$TMP/unconfirmed" "$SCRIPT" >"$TMP/unconfirmed.out" 2>&1; then
  echo "the drill ran without context confirmation" >&2
  exit 1
fi
grep -q 'AGENT_RATELIMIT_OUTAGE_CONFIRM=gke_test_gcp-0' "$TMP/unconfirmed.out"

bash -n "$SCRIPT"
echo "PASS: outage, restore, failed-call cleanup, local probe and context confirmation"
