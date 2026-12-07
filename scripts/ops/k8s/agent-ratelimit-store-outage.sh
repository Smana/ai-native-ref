#!/usr/bin/env bash
# Runbook 04 U9: prove agentgateway's global token budget fails open when its Valkey store is unreachable.
set -euo pipefail
NAMESPACE=agent-gateway
POLICY=agent-ratelimit-store-outage-probe
PROBE=agent-ratelimit-outage-probe
PORT=18082
context="$(kubectl config current-context)"
if [ "${AGENT_RATELIMIT_OUTAGE_CONFIRM:-}" != "$context" ]; then
  echo "set AGENT_RATELIMIT_OUTAGE_CONFIRM=$context to confirm this store-outage drill" >&2
  exit 2
fi

active="$(kubectl get agentruns.maku.ogenki.io -n agents -o json | jq -r '[.items[] | select(.status.phase == "Pending" or .status.phase == "Running")] | length')"
pods="$(kubectl get pods -n agents -o json | jq -r '[.items[] | select(.status.phase == "Pending" or .status.phase == "Running")] | length')"
if [ "$active" != 0 ] || [ "$pods" != 0 ]; then
  echo "refusing the drill beside active runs or pods in agents" >&2
  exit 1
fi
if kubectl get serviceaccount -n agents "$PROBE" >/dev/null 2>&1; then
  echo "$PROBE already exists; this drill owns and deletes its own ServiceAccount" >&2
  exit 1
fi
if kubectl get cnp -n "$NAMESPACE" "$POLICY" >/dev/null 2>&1; then
  echo "$POLICY already exists; remove the stale drill policy before continuing" >&2
  exit 1
fi

TMP="$(mktemp -d)"
chmod 700 "$TMP"
probe_created=0
policy_created=0
pf_pid=""
cleanup() {
  rc=$?
  trap - EXIT INT TERM HUP
  set +e
  cleanup_rc=0
  if [ "$policy_created" = 1 ]; then
    kubectl delete cnp -n "$NAMESPACE" "$POLICY" --ignore-not-found --wait=true --timeout=60s || cleanup_rc=1
  fi
  if [ -n "$pf_pid" ]; then
    kill "$pf_pid" 2>/dev/null
    wait "$pf_pid" 2>/dev/null
  fi
  if [ "$probe_created" = 1 ]; then
    kubectl delete serviceaccount -n agents "$PROBE" --ignore-not-found --wait=true --timeout=60s || cleanup_rc=1
  fi
  rm -rf "$TMP"
  if kubectl get cnp -n "$NAMESPACE" "$POLICY" >/dev/null 2>&1; then
    echo "cleanup failed: $POLICY still exists" >&2
    cleanup_rc=1
  fi
  if [ "$rc" != 0 ]; then exit "$rc"; fi
  exit "$cleanup_rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

probe_created=1
kubectl create serviceaccount "$PROBE" -n agents
kubectl create token "$PROBE" -n agents --audience=agent-router.implementer.public --duration=15m >"$TMP/token"
{ printf 'Authorization: Bearer '; cat "$TMP/token"; } >"$TMP/auth"
kubectl port-forward --address 127.0.0.1 -n "$NAMESPACE" svc/agent-router "$PORT:8080" >"$TMP/port-forward.log" 2>&1 &
pf_pid=$!
ready=000
for _ in $(seq 1 20); do
  ready="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/mcp" || true)"
  [ "$ready" != 000 ] && break
  sleep 1
done
[ "$ready" != 000 ] || { echo "agent-router port-forward did not start" >&2; exit 1; }

call() {
  label=$1
  result="$(curl -sS --max-time 120 -o /dev/null -w '%{http_code} %{time_total}' -H @"$TMP/auth" -H 'content-type: application/json' -d '{"model":"agent-default","max_tokens":8,"messages":[{"role":"user","content":"Reply with ok"}]}' "http://127.0.0.1:$PORT/v1/chat/completions")"
  code="${result%% *}"
  elapsed="${result#* }"
  printf '%s http=%s total_seconds=%s\n' "$label" "$code" "$elapsed"
  [ "$code" = 200 ]
}

call baseline

policy_created=1
kubectl apply -f - <<'YAML'
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: agent-ratelimit-store-outage-probe
  namespace: agent-gateway
spec:
  endpointSelector:
    matchLabels:
      app.kubernetes.io/name: agent-ratelimit
  egressDeny:
    - toEndpoints:
        - matchLabels:
            app.kubernetes.io/instance: xplane-agent-ratelimit-valkey
            app.kubernetes.io/name: valkey
      toPorts:
        - ports:
            - port: "6379"
              protocol: TCP
YAML
kubectl wait -n "$NAMESPACE" cnp/"$POLICY" --for=condition=Valid --timeout=30s
sleep "${OUTAGE_SETTLE_SECONDS:-2}"
call store_outage

kubectl delete cnp -n "$NAMESPACE" "$POLICY" --wait=true --timeout=60s
policy_created=0
sleep "${OUTAGE_SETTLE_SECONDS:-2}"
call restored
