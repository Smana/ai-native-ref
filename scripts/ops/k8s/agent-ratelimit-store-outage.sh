#!/usr/bin/env bash
# Runbook 04 U9: prove agentgateway's global token budget fails open when its Valkey store is unreachable.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAMESPACE=agent-gateway
POLICY=agent-ratelimit-store-outage-probe
PROBE="$ROOT/scripts/ops/k8s/agent-probe.yaml"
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
if kubectl get sandbox -n agents agent-probe >/dev/null 2>&1; then
  echo "agent-probe already exists; this drill owns and deletes its own probe" >&2
  exit 1
fi
if kubectl get cnp -n "$NAMESPACE" "$POLICY" >/dev/null 2>&1; then
  echo "$POLICY already exists; remove the stale drill policy before continuing" >&2
  exit 1
fi

probe_created=0
policy_created=0
cleanup() {
  rc=$?
  trap - EXIT INT TERM HUP
  set +e
  cleanup_rc=0
  if [ "$policy_created" = 1 ]; then
    kubectl delete cnp -n "$NAMESPACE" "$POLICY" --ignore-not-found --wait=true --timeout=60s || cleanup_rc=1
  fi
  if [ "$probe_created" = 1 ]; then
    kubectl delete -f "$PROBE" --ignore-not-found --wait=true --timeout=120s || cleanup_rc=1
  fi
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

call() {
  label=$1
  result="$(kubectl exec -n agents agent-probe -c probe -- sh -c 'curl -sS --max-time 120 -o /dev/null -w "%{http_code} %{time_total}" -H "Authorization: Bearer $(cat /var/run/secrets/probe/public/token)" -H "content-type: application/json" -d "{\"model\":\"agent-default\",\"max_tokens\":8,\"messages\":[{\"role\":\"user\",\"content\":\"Reply with ok\"}]}" http://agent-router.agent-gateway.svc.cluster.local:8080/v1/chat/completions')"
  code="${result%% *}"
  elapsed="${result#* }"
  printf '%s http=%s total_seconds=%s\n' "$label" "$code" "$elapsed"
  [ "$code" = 200 ]
}

probe_created=1
kubectl apply -f "$PROBE"
kubectl wait -n agents sandbox/agent-probe --for=condition=Ready --timeout=10m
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
