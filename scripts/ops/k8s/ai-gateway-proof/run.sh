#!/usr/bin/env bash
# The seven proofs of the ai-gateway design on a local k3d cluster: the real controller,
# this tree's Gateway and policies, a fake model server. Needs docker k3d helm kubectl python3.
# usage: run.sh          (the cluster stays; the last line says how to remove it)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../../../.." && pwd)"
CLUSTER=aigw-proof; tmp="$(mktemp -d)"
export KUBECONFIG="$tmp/kubeconfig"   # never the operator's: every kubectl below hits k3d only
pf=(); stop_pf() { [ ${#pf[@]} -eq 0 ] || kill "${pf[@]}" 2>/dev/null || true; pf=(); }
trap stop_pf EXIT

k3d cluster list "$CLUSTER" >/dev/null 2>&1 || k3d cluster create "$CLUSTER" --agents 1 \
  --image "${K3S_IMAGE:-rancher/k3s:v1.35.0-k3s1}" \
  --k3s-arg '--disable=traefik@server:0' --registry-create "$CLUSTER-registry:0.0.0.0:5111" \
  --kubeconfig-update-default=false --kubeconfig-switch-context=false
k3d kubeconfig get "$CLUSTER" >"$KUBECONFIG"

# The host's Gateway API version and channel (flux/sources/gitrepo-gateway-api.yaml).
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/experimental-install.yaml >/dev/null
for ns in agentgateway-system ai-gateway llm; do kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null; done
kubectl label ns ai-gateway pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

chart="$(sed -n 's/^ *tag: *"\{0,1\}\(v[0-9.]*\).*/\1/p' "$ROOT/infrastructure/base/agentgateway/ocirepositories.yaml" | sort -u)"
[ "$(wc -l <<<"$chart")" = 1 ] || { echo "the two agentgateway charts differ: $chart" >&2; exit 1; }
python3 - "$ROOT/infrastructure/base/agentgateway/helmrelease.yaml" >"$tmp/values.yaml" <<'PY'
import sys, yaml
v = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d)["spec"]["values"]
v["rbac"]["gatewayNamespaces"] = ["ai-gateway"]
yaml.safe_dump(v, sys.stdout)
PY
helm upgrade --install agentgateway-crds oci://cr.agentgateway.dev/charts/agentgateway-crds --version "$chart" -n agentgateway-system --wait >/dev/null
helm upgrade --install agentgateway oci://cr.agentgateway.dev/charts/agentgateway --version "$chart" -n agentgateway-system -f "$tmp/values.yaml" --wait >/dev/null

kubectl -n llm create configmap fake-llm --from-file="$HERE/fake_llm.py" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl kustomize "$ROOT/infrastructure/base/ai-gateway" | python3 "$HERE/prepare.py" | kubectl apply -f -
kubectl apply -f "$HERE/workload.yaml"
kubectl -n ai-gateway wait gateway/ai-gateway --for=condition=Programmed --timeout=180s
kubectl -n llm rollout status deploy/fake-llm --timeout=120s
kubectl -n llm rollout restart deploy/fake-llm >/dev/null && kubectl -n llm rollout status deploy/fake-llm --timeout=120s

forward() {  # one gateway pod: limits and counters are per replica
  stop_pf
  kubectl -n ai-gateway rollout restart deploy/ai-gateway >/dev/null
  kubectl -n ai-gateway rollout status deploy/ai-gateway --timeout=180s
  local pod; pod="$(kubectl -n ai-gateway get pod -l gateway.networking.k8s.io/gateway-name=ai-gateway \
    --field-selector=status.phase=Running --sort-by=.metadata.creationTimestamp -o name | tail -1)"
  kubectl -n ai-gateway port-forward "$pod" 28080:8080 28020:15020 >/dev/null & pf+=($!)
  kubectl -n llm port-forward svc/fake-llm 28000:8000 >/dev/null & pf+=($!)
  for _ in $(seq 30); do curl -sf -o /dev/null localhost:28020/metrics && curl -sf -o /dev/null localhost:28000/seen && return; sleep 1; done
  echo "port-forward never answered" >&2; exit 1
}
export GW=http://127.0.0.1:28080 STATS=http://127.0.0.1:28020 FAKE=http://127.0.0.1:28000
rc=0
echo "== accepted by the controller"
for m in qwen-base qwen-lora qwen asleep; do
  kubectl -n llm get agentgatewaymodel "$m" -o jsonpath="{.metadata.name}: {range .status.parents[*].conditions[*]}{.type}={.status} {end}{'\n'}"
done
echo "== proofs 1-6"; forward; python3 "$HERE/checks.py" main || rc=1
echo "== proof 7"; python3 "$HERE/checks.py" wake "$tmp/label" || rc=1
# A model that sorts first, and new pods: a positional or per-process label would move.
kubectl -n llm get agentgatewaymodel asleep -o json | python3 -c '
import json, sys
d = json.load(sys.stdin); d["metadata"] = {"name": "aaa-first", "namespace": "llm"}; d.pop("status", None)
print(json.dumps(d))' | kubectl apply -f -
forward; python3 "$HERE/checks.py" wake "$tmp/label" || rc=1
echo "== traffic without the controller"
kubectl -n agentgateway-system scale deploy/agentgateway --replicas=0 >/dev/null; sleep 20
python3 "$HERE/checks.py" alive || rc=1
kubectl -n agentgateway-system scale deploy/agentgateway --replicas=1 >/dev/null
echo "== no prompt in the gateway's logs"
if kubectl -n ai-gateway logs -l gateway.networking.k8s.io/gateway-name=ai-gateway --tail=-1 | grep -q PROOFPROMPT; then
  echo "  FAIL a prompt was logged"; rc=1; else echo "  ok   none"; fi
[ "$rc" = 0 ] && echo PASS || echo FAIL
echo "remove the cluster: k3d cluster delete $CLUSTER"
exit "$rc"
