# ai-gateway on agentgateway: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve people and coding clients through a second agentgateway Gateway, `ai-gateway/ai-gateway`, with one key and one hourly token limit per client, then delete Envoy Gateway, Agent Router and the Semantic Router.

**Architecture:** The agentgateway controller and the AI Flux sources move to a shared umbrella, `agentgateway-system`, so `ai-gateway` and `agent-platform` can each be suspended alone. The new gateway is one directory, `infrastructure/base/ai-gateway/`. A k3d harness proves it with the real controller before anything is deleted.

**Tech Stack:** Flux, Gateway API v1.7.0, agentgateway v1.8.1 (`agentgateway.dev/v1alpha1`), External Secrets 2.15.0, Cilium, VictoriaMetrics, k3d, promtool, Python 3 with PyYAML.

**Spec:** [ai-gateway on agentgateway](../specs/2026-12-25-ai-gateway-agentgateway-design.md), decisions S1 to S13 in the [overview](../specs/2026-12-25-self-hosted-serving-overview.md).

## Global Constraints

- **Worktree:** branch from a freshly fetched `origin/main`, run `mise trust`, rebase before every push. Never override `HOME`.
- **Versions:** agentgateway v1.8.1 everywhere (charts, controller, proxy), the same pins as `infrastructure/base/agent-gateway/`.
- **Independence:** the two gateways share the controller. No Secret, policy, limit or network path in common.
- **Limits:** 3,000,000 tokens an hour per client on self-hosted models, 1,000,000 on `tier-frontier`, enforced, per replica. Not a spending cap.
- **Stop rule:** if proof 1, 5 or 7 fails with no fix in our manifests, stop and give the owner the evidence. Nothing is deleted before the proofs pass.
- **Never prune the controller or its CRDs:** deleting an agentgateway CRD deletes every gateway object, Maku's included.
- **Evidence:** `task check` exits 0. A suite that prints `SKIP` is not evidence.
- **Host first:** a cloud-native-ref change merges before the `HOST_REF` bump that needs it.
- **Commits:** conventional, in English, no trailers, one concern each. The owner merges, tags and releases.

## Order of pull requests

| # | Repository | Content | Tasks |
|---|---|---|---|
| 1 | `ai-native-ref` | Gateway objects and k3d proofs. Nothing deploys them yet | 1 |
| 2 | `cloud-native-ref` | What the host must provide first; additive | 2 |
| 3 | `ai-native-ref` | `HOST_REF` bump, the controller made safe to move. **Release A** | 3 |
| 4 | `ai-native-ref` | Shared umbrella, keys, network, telemetry, gate, clients. **Release B** | 4 to 8 |
| 5 | `cloud-native-ref` | Pins release B and adds the umbrella, in one commit | 9 |
| 6 | `ai-native-ref` | Deletes the Envoy stack. **Release C** | 10 |
| 7 | `cloud-native-ref` | Removes the Envoy CRDs, namespaces and rights | 10 |

Release A must be applied on every running cluster before release B. With no cluster running, a new cluster can start at release B.

PR 4 also needs the InferenceService release from plan 1: until then claims render `AIGatewayRoute` objects, which reach the old gateway only.

If the Envoy stack must run before PR 6, first bump Agent Router to 1.2.1 or later and Envoy Gateway to 1.9.5.

## Measured on 2026-12-25

With the pinned v1.8.1 proxy, **standalone**, not through the controller:

- `checks.py` below passes: streamed tool calls on chat and `/v1/messages`, 401 before any model, no key reaches a model, 90/10 split, 429 for one client only, 503 from a dead model.
- `llm.requestModel` works in a limit. `llmRequest.model` does not: the key fails and **all clients fall into one bucket**.
- At metrics time `llm.requestModel` is the served model. The requested name survives only through `transformation.request.metadata`.
- Failed calls report `gen_ai_request_model="_OTHER"`, so error ratios use `agentgateway_requests_total` and its `backend` label.
- `backend` ends in a position, `/llm:model:asleep:3`. If the controller does the same, adding a model renames the wake-up series: proof 7 checks it.
- An `x-api-key` header is refused with 401. Claude Code must use `ANTHROPIC_AUTH_TOKEN`, which sends `Authorization: Bearer`.

## File map

| File | Responsibility |
|---|---|
| `infrastructure/base/ai-gateway/{gateway,parameters,policy,model-catalog,tier-frontier}.yaml` | Runtime objects, exercised by the k3d proofs |
| `infrastructure/base/ai-gateway/clients/*.yaml` | Key store and one file per client |
| `infrastructure/base/ai-gateway/{httproute,network-policy,vmpodscrape,vmrule}.yaml` | Exposure, network, scrape, prices and spending alert |
| `infrastructure/{aws-0,gcp-0}/ai-gateway/` | Cloud overlays |
| `clusters/{aws-0,gcp-0}-agentgateway-system/` | Shared umbrella: controller and AI sources |
| `clusters/{aws-0,gcp-0}-ai-gateway/infrastructure-ai-gateway.yaml` | Child `serving-gateway` |
| `scripts/ops/k8s/ai-gateway-proof/` | k3d harness and handover proof |
| `scripts/ci/flux-schema/assert-ai-gateway.py` | Gate, rewritten |
| `scripts/ci/tests/test-ai-{umbrellas.py,gateway-telemetry.sh}` | New suites |

---

### Task 1: the gateway objects and the k3d proofs

**Files:**
- Create: `scripts/ops/k8s/ai-gateway-proof/{fake_llm.py,checks.py,prepare.py,workload.yaml,run.sh}`
- Create: `infrastructure/base/ai-gateway/{kustomization,gateway,parameters,policy,model-catalog,tier-frontier}.yaml`

**Interfaces:**
- Produces: `Gateway/ai-gateway` in namespace `ai-gateway`, port 8080; policies `clients` and `frontend`; key Secrets selected by `ai-gateway.ogenki.io/api-key: "true"`; metric labels `client` and `requested_model`.
- `workload.yaml` holds the objects plan 1's composition must render for a claim: `AgentgatewayModel` per model, a public weighted one for canaries, and for `completions: true` an `AgentgatewayBackend` **and** an `HTTPRoute`. Align or verify Proof 4 against Plan 1b's canary pattern (`Internal` concrete models with `match.model: <claim>` + `Public` `virtualModel`).

- [ ] **Step 1: write the fake model server**, `fake_llm.py`

```python
"""A fake OpenAI server: chat (plain or streamed, with a tool call), completions, and
GET /seen, what it received. 100 tokens per answer. Stdlib only."""
import http.server
import json

SEEN = []
USAGE = {"prompt_tokens": 60, "completion_tokens": 40, "total_tokens": 100}
CALL = {"id": "call_1", "type": "function", "function": {"name": "read_file", "arguments": '{"path":"main.go"}'}}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, body, ctype="application/json"):
        self.send_response(200)
        self.send_header("content-type", ctype)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(json.dumps(SEEN).encode())

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        SEEN.append({"path": self.path, "model": req.get("model"), "headers": dict(self.headers.items())})
        base = {"id": "x", "created": 1, "model": req.get("model")}
        if self.path.endswith("/v1/completions"):
            return self.reply(json.dumps({**base, "object": "text_completion", "usage": USAGE, "choices": [
                {"index": 0, "text": "return a + b", "finish_reason": "stop"}]}).encode())
        tools = bool(req.get("tools"))
        message = {"role": "assistant", "content": None if tools else "ok", **({"tool_calls": [CALL]} if tools else {})}
        finish = "tool_calls" if tools else "stop"
        if not req.get("stream"):
            return self.reply(json.dumps({**base, "object": "chat.completion", "usage": USAGE, "choices": [
                {"index": 0, "message": message, "finish_reason": finish}]}).encode())
        delta = {"role": "assistant", **({"tool_calls": [{"index": 0, **CALL}]} if tools else {"content": "ok"})}
        chunk = {**base, "object": "chat.completion.chunk"}
        events = [{**chunk, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                  {**chunk, "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]},
                  {**chunk, "choices": [], "usage": USAGE}]
        self.reply(b"".join(b"data: " + json.dumps(e).encode() + b"\n\n" for e in events) + b"data: [DONE]\n\n",
                   "text/event-stream")


http.server.ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
```

- [ ] **Step 2: write the proofs**, `checks.py`

```python
"""The seven proofs, against one gateway pod. Stdlib only.

usage: checks.py main | wake LABEL_FILE | alive     (GW, STATS and FAKE are base URLs)
"""
import collections
import json
import os
import re
import sys
import urllib.error
import urllib.request

GW, STATS, FAKE = (os.environ[k] for k in ("GW", "STATS", "FAKE"))
TOOL = {"type": "object", "properties": {"path": {"type": "string"}}}
FAILS = []


def check(name, ok, detail=""):
    print(f"  {'ok  ' if ok else 'FAIL'} {name}{'' if ok else ' -- ' + str(detail)[:400]}")
    if not ok:
        FAILS.append(name)


def http(url, body=None, key=None, **headers):
    h = {k.replace("_", "-"): v for k, v in headers.items()}
    if body is not None:
        h.setdefault("content-type", "application/json")
    if key:
        h["authorization"] = f"Bearer {key}"
    req = urllib.request.Request(url, json.dumps(body).encode() if body is not None else None, h)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def chat(model, key, **extra):
    return http(f"{GW}/v1/chat/completions",
                {"model": model, "messages": [{"role": "user", "content": "PROOFPROMPT"}], **extra}, key)


def seen():
    return json.loads(http(f"{FAKE}/seen")[1])


def series(name):
    out = []
    for line in http(f"{STATS}/metrics")[1].splitlines():
        m = re.match(rf"{name}{{(.*)}} (\S+)$", line)
        if m:
            out.append((dict(re.findall(r'(\w+)="([^"]*)"', m.group(1))), float(m.group(2))))
    return out


def main():
    # Empty-body GET: proves json(request.body).model in policy.yaml does not break GET.
    code, body = http(f"{GW}/v1/models", key="k-alice")
    ids = {m["id"] for m in json.loads(body).get("data", [])} if code == 200 else set()
    check("1 GET /v1/models lists public models only",
          code == 200 and {"qwen", "asleep", "tier-frontier"} <= ids and not ({"qwen-base", "qwen-lora"} & ids), (code, body))
    check("5 GET /v1/models without a key is 401", http(f"{GW}/v1/models")[0] == 401)

    openai_tool = {"type": "function", "function": {"name": "read_file", "parameters": TOOL}}
    code, body = chat("qwen", "k-alice", stream=True, stream_options={"include_usage": True}, tools=[openai_tool])
    check("1 streamed chat with a tool call", code == 200 and '"read_file"' in body and "[DONE]" in body, (code, body))

    code, body = http(f"{GW}/v1/completions", {"model": "qwen-base", "prompt": "def add(a, b):", "max_tokens": 8}, "k-alice")
    check("2 /v1/completions", code == 200 and "return a + b" in body, (code, body))
    check("2 its path is unchanged", seen()[-1]["path"] == "/v1/completions", seen()[-1])

    code, body = http(f"{GW}/v1/messages", {
        "model": "qwen", "max_tokens": 64, "stream": True, "messages": [{"role": "user", "content": "PROOFPROMPT"}],
        "tools": [{"name": "read_file", "input_schema": TOOL}]}, "k-alice", anthropic_version="2023-06-01")
    check("3 streamed /v1/messages with a tool call",
          code == 200 and all(s in body for s in ("message_start", '"tool_use"', "read_file", "message_stop")), (code, body))

    before = len(seen())
    codes = [http(f"{GW}{p}", {"model": m, "messages": [], "prompt": ""}, k)[0]
             for p, m in (("/v1/chat/completions", "qwen"), ("/v1/chat/completions", "asleep"),
                          ("/v1/messages", "qwen"), ("/v1/completions", "qwen-base"))
             for k in (None, "k-wrong")]
    check("5 no key and a wrong key are 401", set(codes) == {401}, codes)
    check("5 no refused call reached a model", len(seen()) == before, len(seen()) - before)
    asleep_reqs = [(lb, v) for lb, v in series("agentgateway_requests_total")
                   if "asleep" in lb.get("backend", "") and v > 0]
    check("5 refused calls left stopped model backend counter at 0", not asleep_reqs, asleep_reqs)

    for _ in range(200):
        chat("qwen", "k-bulk")
    split = collections.Counter(s["model"] for s in seen()[before:])
    check("4 90/10 split", 5 <= split["qwen-lora"] <= 40 and split["qwen-lora"] + split["qwen-base"] == 200, split)
    leaks = [s for s in seen() if "k-" in json.dumps(s["headers"])]
    check("5 no model ever saw a key", not leaks, leaks[:1])

    code, _ = chat("tier-frontier", "k-alice")
    check("6 tier-frontier answers within its limit", code == 200, code)
    check("6 it sends glm-5.4 and the platform's key",
          seen()[-1]["model"] == "glm-5.4" and "zai-fake" in json.dumps(seen()[-1]["headers"]), seen()[-1])
    # run.sh lowered the limits to 150 (tier-frontier) and 100000 tokens an hour.
    codes = [chat("tier-frontier", "k-alice")[0] for _ in range(2)]
    check("6 over its tier-frontier limit, alice gets 429", codes == [200, 429], codes)
    rl_429 = sum(v for lb, v in series("agentgateway_requests_total") if lb.get("status") == "429")
    print(f"  rate-limit 429 metric count: {rl_429} (if 0, adjust Task 7 panel 51 description)")
    check("6 bob does not", chat("tier-frontier", "k-bob")[0] == 200)
    check("6 alice's self-hosted limit is separate", chat("qwen", "k-alice")[0] == 200)

    cost = [(lb.get("client"), lb.get("requested_model"), v) for lb, v in series("agentgateway_gen_ai_client_cost_usd_total")]
    check("cost is counted per client", {("alice", "tier-frontier"), ("bob", "tier-frontier")} == {c[:2] for c in cost if c[2] > 0}, cost)


def wake(path):
    code, body = chat("asleep", "k-alice")
    check("7 a stopped model answers 503", code == 503, (code, body))
    labels = {lb["backend"] for lb, v in series("agentgateway_requests_total")
              if lb.get("requested_model") == "asleep" and lb.get("status") == "503" and v > 0}
    check("7 the wake-up counter has one backend", len(labels) == 1, series("agentgateway_requests_total"))
    print(f"  wake-up label: {labels}")
    now = "".join(labels)
    if os.path.exists(path):
        check("7 the label is stable", open(path).read() == now, (open(path).read(), now))
    open(path, "w").write(now)


def alive():
    check("traffic continues without the controller", chat("qwen", "k-bob")[0] == 200)


if __name__ == "__main__":
    {"main": main, "wake": lambda: wake(sys.argv[2]), "alive": alive}[sys.argv[1]]()
    sys.exit(1 if FAILS else 0)
```

- [ ] **Step 3: write `prepare.py`**, which keeps what a bare k3d can run

```python
"""kustomize output of infrastructure/base/ai-gateway on stdin -> what a bare k3d can apply.
Kept: the Gateway, its parameters, policies, catalog and tier-frontier, unchanged except that
tier-frontier calls the fake, and the limits are low enough to reach."""
import sys

import yaml

KEEP = {"Gateway", "AgentgatewayParameters", "AgentgatewayPolicy", "AgentgatewayModel", "ConfigMap"}
LIMITS = (150, 100000)
docs = [d for d in yaml.safe_load_all(sys.stdin) if d and d["kind"] in KEEP]
for d in docs:
    if d["kind"] == "AgentgatewayModel":
        d["spec"]["baseURL"] = "http://fake-llm.llm.svc.cluster.local:8000/api/paas/v4"
    limits = ((d["spec"] if "spec" in d else {}).get("traffic") or {}).get("rateLimit")
    for entry, tokens in zip((limits or {}).get("conditional") or [], LIMITS):
        entry["policy"]["local"][0]["tokens"] = tokens
yaml.safe_dump_all(docs, sys.stdout, sort_keys=False)
```

- [ ] **Step 4: write `workload.yaml`**

```yaml
# What an InferenceService claim renders (plan 1), over one fake server, plus the keys
# External Secrets would write. `asleep` is a Service with no endpoint: a model at zero.
# Note (Proof 4): verify/align with Plan 1b's canary pattern (Internal concrete models with
# match.model: <claim> + Public virtualModel) so the k3d proof matches the real composition.
apiVersion: v1
kind: Service
metadata: {name: fake-llm, namespace: llm}
spec: {selector: {app: fake-llm}, ports: [{port: 8000}]}
---
apiVersion: v1
kind: Service
metadata: {name: asleep, namespace: llm}
spec: {selector: {app: nothing-runs-here}, ports: [{port: 8000}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: fake-llm, namespace: llm}
spec:
  selector: {matchLabels: {app: fake-llm}}
  template:
    metadata: {labels: {app: fake-llm}}
    spec:
      containers:
        - name: fake
          image: python:3.14-alpine
          command: [python3, /srv/fake_llm.py]
          readinessProbe: {tcpSocket: {port: 8000}}
          volumeMounts: [{name: srv, mountPath: /srv}]
      volumes: [{name: srv, configMap: {name: fake-llm}}]
---
apiVersion: v1
kind: Secret
metadata: {name: zai-api-key, namespace: ai-gateway}
stringData: {apiKey: zai-fake}
---
apiVersion: v1
kind: Secret
metadata: {name: client-alice, namespace: ai-gateway, labels: {ai-gateway.ogenki.io/api-key: "true"}}
stringData: {alice: '{"key":"k-alice","metadata":{"client":"alice"}}'}
---
apiVersion: v1
kind: Secret
metadata: {name: client-bob, namespace: ai-gateway, labels: {ai-gateway.ogenki.io/api-key: "true"}}
stringData: {bob: '{"key":"k-bob","metadata":{"client":"bob"}}'}
---
apiVersion: v1
kind: Secret
metadata: {name: client-bulk, namespace: ai-gateway, labels: {ai-gateway.ogenki.io/api-key: "true"}}
stringData: {bulk: '{"key":"k-bulk","metadata":{"client":"bulk"}}'}
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata: {name: qwen-base, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  visibility: Internal
  provider: Custom
  custom:
    backendRef: {name: fake-llm, port: 8000}
    formats: [{type: Completions}]
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata: {name: qwen-lora, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  visibility: Internal
  provider: Custom
  custom:
    backendRef: {name: fake-llm, port: 8000}
    formats: [{type: Completions}]
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata: {name: qwen, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  virtualModel:
    weighted:
      targets:
        - {modelRef: {name: qwen-base}, weight: 90}
        - {modelRef: {name: qwen-lora}, weight: 10}
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata: {name: asleep, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  provider: Custom
  custom:
    backendRef: {name: asleep, port: 8000}
    formats: [{type: Completions}]
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayBackend
metadata: {name: qwen-completions, namespace: llm}
spec:
  ai:
    provider:
      custom: {formats: [{type: Completions}]}
      host: fake-llm.llm.svc.cluster.local
      port: 8000
  policies:
    ai:
      routes: {/v1/completions: Detect}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: qwen-completions, namespace: llm}
spec:
  parentRefs: [{name: ai-gateway, namespace: ai-gateway}]
  rules:
    - matches: [{path: {type: Exact, value: /v1/completions}}]
      backendRefs: [{group: agentgateway.dev, kind: AgentgatewayBackend, name: qwen-completions}]
```

- [ ] **Step 5: write `run.sh`** and make it executable

```bash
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
kubectl -n llm rollout restart deploy/fake-llm >/dev/null && kubectl -n llm rollout status deploy/fake-llm >/dev/null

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
```

- [ ] **Step 6: run it and see it fail**

Run: `scripts/ops/k8s/ai-gateway-proof/run.sh`
Expected: the cluster and controller come up, then `kubectl kustomize` fails with `no such file or directory` for `infrastructure/base/ai-gateway`.

- [ ] **Step 7: write the gateway**, `infrastructure/base/ai-gateway/gateway.yaml`

```yaml
# The human and system gateway (serving). It shares agentgateway's controller with
# the agents' gateways and nothing else: own namespace, keys, limits and policies.
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: ai-gateway
  namespace: ai-gateway
spec:
  gatewayClassName: agentgateway
  infrastructure:
    parametersRef:
      group: agentgateway.dev
      kind: AgentgatewayParameters
      name: ai-gateway
  listeners:
    - name: http
      port: 8080
      protocol: HTTP
      allowedRoutes:
        kinds:
          - group: agentgateway.dev
            kind: AgentgatewayModel
          - group: gateway.networking.k8s.io
            kind: HTTPRoute
        namespaces:
          from: Selector
          selector:
            matchExpressions:
              - key: kubernetes.io/metadata.name
                operator: In
                values: [ai-gateway, llm]
```

- [ ] **Step 8: write `parameters.yaml`**

```yaml
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayParameters
metadata:
  name: ai-gateway
  namespace: ai-gateway
spec:
  image:
    registry: cr.agentgateway.dev
    repository: agentgateway
    tag: v1.8.1
    digest: sha256:d6298255637ec9712b02287d7eb097dc419dd2093b0946567714b51838b9b695
  logging:
    format: json
  modelCatalog:
    sources:
      - configMap:
          name: ai-gateway-model-catalog
  # A streamed answer may last ten minutes; a rollout waits for it.
  shutdown:
    min: 10
    max: 660
  resources:
    requests:
      cpu: 100m
      memory: 128Mi
    limits:
      cpu: "1"
      memory: 1Gi
  deployment:
    spec:
      replicas: 2
      template:
        spec:
          securityContext:
            runAsNonRoot: true
            seccompProfile:
              type: RuntimeDefault
          topologySpreadConstraints:
            - maxSkew: 1
              topologyKey: kubernetes.io/hostname
              whenUnsatisfiable: ScheduleAnyway
              labelSelector:
                matchLabels:
                  gateway.networking.k8s.io/gateway-name: ai-gateway
          containers:
            - name: agentgateway
              securityContext:
                seccompProfile:
                  type: RuntimeDefault
              livenessProbe:
                httpGet:
                  path: /healthz/ready
                  port: 15021
                periodSeconds: 10
  service:
    spec:
      type: ClusterIP
  podDisruptionBudget:
    spec:
      minAvailable: 1
```

- [ ] **Step 9: write `policy.yaml`**

```yaml
# Who may call, how much, and what is recorded.
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayPolicy
metadata:
  name: clients
  namespace: ai-gateway
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: ai-gateway
  traffic:
    # Strict: no key or a wrong one is a 401 before any model is chosen. The proxy
    # removes the Authorization header it validated.
    apiKeyAuthentication:
      mode: Strict
      secretSelector:
        matchLabels:
          ai-gateway.ogenki.io/api-key: "true"
    # The name the client asked for. At metrics time llm.requestModel is already the
    # served model, so a canary could not be compared with its base without this.
    transformation:
      request:
        metadata:
          requested_model: json(request.body).model
    # Per proxy replica, reset by a restart: abuse protection, not a spending cap.
    # The key must never fail to evaluate: a failing key puts every client in ONE
    # bucket. assert-ai-gateway.py therefore requires metadata.client in every key.
    rateLimit:
      conditional:
        - condition: llm.requestModel == "tier-frontier"
          policy:
            local:
              - key: apiKey.client
                tokens: 1000000
                unit: Hours
        - policy:
            local:
              - key: apiKey.client
                tokens: 3000000
                unit: Hours
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayPolicy
metadata:
  name: frontend
  namespace: ai-gateway
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: ai-gateway
  frontend:
    http:
      maxBufferSize: 8Mi
    # Names only. Never llm.prompt, llm.completion or a body (SC5).
    accessLog:
      attributes:
        add:
          - name: client
            expression: apiKey.client
          - name: requested_model
            expression: metadata.requested_model
    metrics:
      attributes:
        add:
          - name: client
            expression: apiKey.client
          - name: requested_model
            expression: metadata.requested_model
```

- [ ] **Step 10: write `tier-frontier.yaml`**

```yaml
# The hosted model, on the platform's existing Z.ai key. glm-5.4 is the row the
# price table holds and what the agents' tier-frontier serves.
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata:
  name: tier-frontier
  namespace: ai-gateway
spec:
  parentRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: ai-gateway
  match:
    model: tier-frontier
  provider: Custom
  baseURL: https://api.z.ai/api/paas/v4
  custom:
    providerOverride: zai
    formats:
      - type: Completions
  policies:
    auth:
      secretRef:
        name: zai-api-key
        key: apiKey
    transformations:
      - field: model
        expression: '"glm-5.4"'
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: zai-api-key
  namespace: ai-gateway
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao-platform
  target:
    creationPolicy: Owner
    deletionPolicy: Retain
    name: zai-api-key
    template:
      type: Opaque
      data:
        apiKey: "{{ .api_key }}"
  data:
    - secretKey: api_key  # pragma: allowlist secret
      remoteRef:
        key: runlore/credentials
        property: GLM_API_KEY  # pragma: allowlist secret
```

- [ ] **Step 11: write the catalog and `kustomization.yaml`.** Task 6 makes the catalog generated.

```bash
sed 's/name: agent-model-catalog/name: ai-gateway-model-catalog/; s/namespace: agent-gateway/namespace: ai-gateway/' \
  infrastructure/base/agent-gateway/model-catalog.yaml > infrastructure/base/ai-gateway/model-catalog.yaml
cat > infrastructure/base/ai-gateway/kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - gateway.yaml
  - parameters.yaml
  - policy.yaml
  - model-catalog.yaml
  - tier-frontier.yaml
Y
```

- [ ] **Step 12: run the proofs**

Run: `scripts/ops/k8s/ai-gateway-proof/run.sh 2>&1 | tee /tmp/aigw-proof.log`
Expected: every model `Accepted=True`, no `FAIL`, last lines `PASS` and the removal command.

| Failure | What to do |
|---|---|
| 1 or 5 | **Stop rule.** Give the owner the log |
| 7, `the label is stable` | The label is positional. Tell plan 1 to match KEDA on `requested_model="<model>",status="503"` instead of `backend`, change `wake()` to assert that series, run again. If that series is missing too: **stop rule** |
| 6 | The conditional limit does not work through the controller. Fallback: one unconditional limit of 1,000,000 on `apiKey.client`, and tell the owner the two values cannot differ |
| 2 | Only autocomplete is affected. Report it, continue without `completions: true` |
| A model not `Accepted` with `NotAllowedByListeners` | Cross-namespace attachment. Check the listener's `allowedRoutes` first; no `ReferenceGrant` is needed for a `parentRef` |

- [ ] **Step 13: keep the evidence and commit.** Add the versions, the date, the printed wake-up label and the 429 metric count to this plan under "Measured".

```bash
git add scripts/ops/k8s/ai-gateway-proof infrastructure/base/ai-gateway docs/superpowers/plans
git commit -m "feat(ai-gateway): add the agentgateway gateway and its k3d proofs"
```

`k3d cluster delete aigw-proof` removes the cluster. An agent asks the owner before running it. Keep it for Task 3.

---

### Task 2: what the host must provide first (`cloud-native-ref`)

**Files:**
- Create: `namespaces/base/ai-gateway.yaml`, `opentofu/{aws,gcp}/openbao/management/policies/ai-gateway-keys.hcl`
- Modify: `namespaces/base/kustomization.yaml`, `infrastructure/base/gapi/platform-tailscale-general-gateway.yaml`, `infrastructure/base/crossplane/rbac/aggregate-rbac.yaml`, `opentofu/{aws,gcp}/openbao/management/policies.tf`, `opentofu/aws/eks/configure/openbao.tf`, `opentofu/gcp/gke/configure/openbao.tf`, `scripts/ci/flux-schema/{ai-boundary.yaml,assert-cloud-shape.py,gen-catalog.sh}`, `scripts/ci/check-policy-gate-coverage.sh`, `.policy.yml`, `.gitignore`
- Test: `scripts/ci/tests/test-openbao-agent-mounts.sh`

**Interfaces:**
- Produces: namespace `ai-gateway`; JWT role and policy `ai-gateway-keys` for ServiceAccount `ai-gateway/ai-gateway-keys`; umbrella name `agentgateway-system`; Crossplane rights on `agentgatewaymodels` and `agentgatewaybackends`.

**Approved by the owner on 2026-12-25 (S10).** The host's `external-secrets` identity "writes NOTHING, anywhere", on purpose: a shared identity that writes would let any namespace overwrite another's secret. This task keeps that rule and adds a **separate** identity, usable from `ai-gateway` only, that writes under `platform/ai-gateway/clients/` only.

- [ ] **Step 1: write the failing test.** Append to `test-openbao-agent-mounts.sh`, before its final `[ "$fails" -eq 0 ]`:

```bash
# ai-gateway's client keys: the only store that writes, on one prefix, from one ServiceAccount.
for cloud in aws gcp; do
  f="$ROOT/opentofu/$cloud/openbao/management/policies/ai-gateway-keys.hcl"
  [ -f "$f" ] || { fail "$cloud: policies/ai-gateway-keys.hcl is missing"; continue; }
  grep -E '^[[:space:]]*path "' "$f" | grep -vE '"(platform/(data|metadata)/ai-gateway/clients/\*|auth/token/(lookup|renew)-self)"' \
    && fail "$cloud: ai-gateway-keys grants a path outside platform/ai-gateway/clients/"
done
grep -A3 'ai-gateway-keys = {' "$ROOT/opentofu/aws/eks/configure/openbao.tf" | grep -q 'namespace *= "ai-gateway"' || fail "aws: no ai-gateway-keys role"
grep -A3 'ai-gateway-keys = {' "$ROOT/opentofu/gcp/gke/configure/openbao.tf" | grep -q 'namespace *= "ai-gateway"' || fail "gcp: no ai-gateway-keys role"
for f in "$ROOT"/opentofu/aws/openbao/management/policies/external-secrets.hcl "$ROOT"/opentofu/shared/modules/openbao-store-of-record/policies/external-secrets.hcl; do
  grep -A1 'path "platform/' "$f" | grep -E 'create|update|delete' && fail "$f: the shared store must stay read-only"
done
```

Run: `bash scripts/ci/tests/test-openbao-agent-mounts.sh`
Expected: `FAIL  aws: policies/ai-gateway-keys.hcl is missing` and three more.

- [ ] **Step 2: the policy**, the same file for both clouds

```hcl
# ai-gateway's own store (SecretStore ai-gateway/ai-gateway-keys): writes the generated client
# keys where their owners read them. One prefix. `external-secrets` stays read-only.
path "platform/data/ai-gateway/clients/*" {
  capabilities = ["create", "update", "read", "delete"]
}

path "platform/metadata/ai-gateway/clients/*" {
  capabilities = ["create", "update", "read", "delete", "list"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}

path "auth/token/renew-self" {
  capabilities = ["update"]
}
```

In `policies.tf`, beside `merge_gate_secrets` (AWS uses `file("policies/…")`, GCP `file("${path.module}/policies/…")`):

```hcl
resource "vault_policy" "ai_gateway_keys" {
  name   = "ai-gateway-keys"
  policy = file("policies/ai-gateway-keys.hcl")
}
```

In both `configure/openbao.tf`, inside `openbao_roles`:

```hcl
    ai-gateway-keys = {
      service_account = "ai-gateway-keys"
      namespace       = "ai-gateway"
      policies        = ["default", "ai-gateway-keys"]
    }
```

- [ ] **Step 3: namespace, listener and Crossplane rights**

```yaml
# namespaces/base/ai-gateway.yaml, listed in namespaces/base/kustomization.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: ai-gateway
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
```

Add `- ai-gateway` before `- apps` in `platform-tailscale-general`'s namespace list. In `aggregate-rbac.yaml`, role `inference-service:aggregate-to-crossplane`:

```yaml
  - apiGroups: ["agentgateway.dev"]
    resources: ["agentgatewaymodels", "agentgatewaymodels/status", "agentgatewaybackends", "agentgatewaybackends/status"]
    verbs: ["*"]
```

- [ ] **Step 4: the boundary, `.gitignore`, policy guardrails and gates.** They must accept the tree both with and without the Envoy stack.

```bash
sed -i -e 's/(ai-gateway|llm-platform|agent-platform)\//(agentgateway-system|ai-gateway|llm-platform|agent-platform)\//' \
  -e 's/|agentgateway-poc)\//|agentgateway-poc|ai-gateway)\//' \
  -e 's/^umbrellas: \[/umbrellas: [agentgateway-system, /' scripts/ci/flux-schema/ai-boundary.yaml
sed -i 's/(ai-gateway|llm-platform)\\\.yaml/(agentgateway-system|ai-gateway|llm-platform)\\.yaml/' .policy.yml
sed -i -e '/"overlay-infrastructure-gcp-0-\(envoy-ai-gateway\|envoy-gateway\|vllm-semantic-router\)\.yaml",/d' \
  -e 's/|envoy-ai-gateway|envoy-gateway|vllm-semantic-router)/|ai-gateway|envoy-ai-gateway|envoy-gateway|vllm-semantic-router)/' \
  scripts/ci/flux-schema/assert-cloud-shape.py
git diff --stat
```

- Do **not** add `"clusters/gcp-0-agentgateway-system"` to `UMBRELLAS` in `assert-cloud-shape.py` yet: the directory does not exist until Release B, so adding it here breaks PR 2 and Release A CI. Task 9 (PR 5) adds it alongside the umbrella.
- Add `/clusters/*-agentgateway-system/` and `/infrastructure/*/ai-gateway/` to `.gitignore` (required by `ai-overlay.sh`; Task 10 Step 5 prunes the deleted Envoy entries).
- In `.policy.yml`, also add `ai-gateway-keys.hcl` (under the OpenBao policy path patterns) and `^clusters/[^/]+-agentgateway-system/` (alongside the other AI umbrella directory rules).
- In `scripts/ci/check-policy-gate-coverage.sh`, also scan `clusters/*-agentgateway-system/*.yaml`.

In `check_gcp0_secrets`, change `if es is None:` for `ai-gateway-api-keys` to `if es is None and not docs: pass` followed by `elif es is None:`. In `gen-catalog.sh`, wrap each of the four Agent Router blocks (read lines 87-102, render 222-228, extract 261, verify 288-291) in:

```bash
if [[ -f "flux/sources/ocirepo-envoy-ai-gateway-crds.yaml" ]]; then
  # the existing block, unchanged
fi
```

- [ ] **Step 5: run the host's checks and commit**

Run: `bash scripts/ci/tests/test-openbao-agent-mounts.sh && ./scripts/ci/validate-manifests.sh`
Expected: `PASS`, then exit 0.

```bash
git checkout -b feat/ai-gateway-prerequisites && git add -A
git commit -m "feat(ai-gateway): provide the namespace, key store role and rights for serving"
```

The owner applies the two OpenTofu stacks (`openbao/management`, then `eks/configure` or `gke/configure`). The plan must show additions only.

---

### Task 3: make the controller safe to move (release A)

**Files:**
- Modify: `HOST_REF`, `HOST-CONTRACT.md`, `clusters/{aws-0,gcp-0}-agent-platform/infrastructure-agentgateway.yaml`, `clusters/{aws-0,gcp-0}-ai-gateway/flux-sources-ai.yaml`
- Create: `scripts/ops/k8s/ai-gateway-proof/handover.sh`

**Interfaces:**
- Produces: Kustomization `agentgateway` carrying `deletionPolicy: Orphan` and `kustomize.toolkit.fluxcd.io/prune: disabled`, plus `ai-sources` carrying `kustomize.toolkit.fluxcd.io/prune: disabled` so it is not transiently deleted/recreated during handover. Task 4 moves both files intact.

- [ ] **Step 1: write the handover proof**, `handover.sh`

```bash
#!/usr/bin/env bash
# Proves the Flux handover on the k3d cluster run.sh made: a child Kustomization that owns a CRD
# moves from one umbrella to another, and the CRD and its objects survive.
# usage: handover.sh [--unprepared]   (the control: skips the preparation; the CRD must be lost)
set -euo pipefail
CLUSTER=aigw-proof; tmp="$(mktemp -d)"; export KUBECONFIG="$tmp/kubeconfig"
k3d kubeconfig get "$CLUSTER" >"$KUBECONFIG"
flux install --components=source-controller,kustomize-controller >/dev/null

tree() {  # tree <umbrella that lists the child> <prepared: yes|no>
  rm -rf "$tmp/t"; mkdir -p "$tmp/t"/{agents,shared,ctrl}
  cat >"$tmp/t/ctrl/crd.yaml" <<'Y'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata: {name: gws.proof.ogenki.io}
spec:
  group: proof.ogenki.io
  scope: Namespaced
  names: {kind: Gw, plural: gws, singular: gw}
  versions: [{name: v1, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}]
Y
  local u; for u in agents shared; do
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: keep-%s, namespace: flux-system}\n' "$u" >"$tmp/t/$u/keep.yaml"
  done
  cat >"$tmp/t/$1/ctrl.yaml" <<Y
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: ctrl
  namespace: flux-system
$([ "$2" = yes ] && printf '  annotations: {kustomize.toolkit.fluxcd.io/prune: disabled}')
spec:
  prune: true
$([ "$2" = yes ] && printf '  deletionPolicy: Orphan')
  interval: 1h
  path: ./ctrl
  sourceRef: {kind: OCIRepository, name: tree}
Y
  flux push artifact oci://localhost:5111/tree:latest --path "$tmp/t" --source local --revision "$RANDOM" --insecure-registry >/dev/null
  flux reconcile source oci tree >/dev/null
  # agents first: the order that would prune the child before its new parent adopts it.
  for u in agents shared; do flux reconcile kustomization "$u" >/dev/null; done
}
kubectl apply -f - >/dev/null <<Y
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: {name: tree, namespace: flux-system}
spec: {interval: 1h, insecure: true, url: "oci://$CLUSTER-registry:5000/tree", ref: {tag: latest}}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: agents, namespace: flux-system}
spec: {prune: true, interval: 1h, path: ./agents, sourceRef: {kind: OCIRepository, name: tree}}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: shared, namespace: flux-system}
spec: {prune: true, interval: 1h, path: ./shared, sourceRef: {kind: OCIRepository, name: tree}}
Y
prepared=yes; [ "${1:-}" = --unprepared ] && prepared=no
tree agents no
kubectl wait --for=condition=Established crd/gws.proof.ogenki.io --timeout=60s
printf 'apiVersion: proof.ogenki.io/v1\nkind: Gw\nmetadata: {name: live, namespace: default}\n' | kubectl apply -f -
uid="$(kubectl get crd gws.proof.ogenki.io -o jsonpath='{.metadata.uid}')"
tree agents "$prepared"
tree shared "$prepared"; sleep 10
now="$(kubectl get crd gws.proof.ogenki.io -o jsonpath='{.metadata.uid}' 2>/dev/null || true)"
owner="$(kubectl -n flux-system get kustomization ctrl -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}')"
live="$(kubectl get gws.proof.ogenki.io live -o name 2>/dev/null || true)"
echo "prepared=$prepared crd_kept=$([ "$uid" = "$now" ] && echo yes || echo no) object_kept=${live:-no} owner=$owner"
if [ "$prepared" = no ]; then [ "$uid" != "$now" ] || { echo "FAIL the control lost nothing: this test proves nothing"; exit 1; }
else [ "$uid" = "$now" ] && [ -n "$live" ] && [ "$owner" = shared ] || { echo FAIL; exit 1; }; fi
echo PASS
```

- [ ] **Step 2: run the control, then the prepared move**, on Task 1's cluster

Run: `scripts/ops/k8s/ai-gateway-proof/handover.sh --unprepared`
Expected: `prepared=no crd_kept=no object_kept=no …` and `PASS`: a bare move does destroy the CRD.

Run: `scripts/ops/k8s/ai-gateway-proof/handover.sh`
Expected: `prepared=yes crd_kept=yes object_kept=gw.proof.ogenki.io/live owner=shared`, `PASS`.

If the second run loses the CRD, stop: do not make release B.

- [ ] **Step 3: prepare the real children**, on both clouds

```bash
for c in aws-0 gcp-0; do
  sed -i -e 's#^  namespace: flux-system$#&\n  annotations:\n    kustomize.toolkit.fluxcd.io/prune: disabled#' \
    -e 's#^  prune: true$#&\n  deletionPolicy: Orphan#' clusters/$c-agent-platform/infrastructure-agentgateway.yaml
  sed -i 's#^  namespace: flux-system$#&\n  annotations:\n    kustomize.toolkit.fluxcd.io/prune: disabled#' \
    clusters/$c-ai-gateway/flux-sources-ai.yaml
done
git diff clusters
```

Expected: three added lines in each `infrastructure-agentgateway.yaml`, and two (`annotations` + `prune: disabled`) in each `flux-sources-ai.yaml` to prevent transient delete/recreate of `Kustomization/ai-sources` during handover.

- [ ] **Step 4: bump the host and the contract.** Put Task 2's merge commit in `HOST_REF`. In `HOST-CONTRACT.md` set the version to `11` (or `12` if Plan 2 merges first) and add the row, then edit H1 and H5 to match:

```markdown
| 11 | **Contract version 11** (ai-gateway on agentgateway). H1 Umbrellas adds `agentgateway-system`, which `ai-gateway` and `agent-platform` depend on; `agent-platform` no longer depends on `ai-gateway`. H4: `platform-tailscale-general` admits namespace `ai-gateway`. H5: namespace `ai-gateway`; the JWT role `ai-gateway-keys`, which writes `platform/ai-gateway/clients/` only; `openbao-platform` also serves those keys to `apps` and `promptfoo`. |
```

- [ ] **Step 5: check and commit**

Run: `task check`
Expected: exit 0.

```bash
git commit -am "feat(agent-platform): keep the agentgateway controller when its umbrella changes"
```

The owner releases this as release A. On a running cluster, verify before going on:

```bash
kubectl -n flux-system get kustomization agentgateway ai-sources \
  -o jsonpath='{range .items[*]}{.metadata.name}: {.spec.deletionPolicy} {.metadata.annotations.kustomize\.toolkit\.fluxcd\.io/prune}{"\n"}{end}'
```

Expected: `agentgateway: Orphan disabled` and `ai-sources:  disabled`.

---

### Task 4: the shared umbrella

**Files:**
- Create: `scripts/ci/tests/test-ai-umbrellas.py`, `clusters/{aws-0,gcp-0}-agentgateway-system/kustomization.yaml`
- Move: `clusters/<c>-agent-platform/infrastructure-agentgateway.yaml`, `clusters/<c>-ai-gateway/{flux-sources-ai.yaml,sources/}` to `clusters/<c>-agentgateway-system/`
- Modify: `clusters/<c>-{agent-platform,ai-gateway}/kustomization.yaml`

**Interfaces:**
- Consumes: Task 3's two settings.
- Produces: umbrella directory `clusters/<c>-agentgateway-system`, children `ai-sources` and `agentgateway`. The sources move too: `agent-platform` reads five of them from `ai-gateway`'s umbrella today.

- [ ] **Step 1: write the failing test**

```python
#!/usr/bin/env python3
# requires: python3
"""ai-gateway and agent-platform can each be suspended alone (SC2): what both need lives in
agentgateway-system, and neither depends on a child of the other. The real tree."""
import pathlib
import sys

try:
    import yaml
except ImportError:
    print("SKIP: pyyaml not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
SHARED, PEERS = "agentgateway-system", ("ai-gateway", "agent-platform")
problems = []


def children(cluster, umbrella):
    """Flux Kustomizations the umbrella's kustomization.yaml really lists, by name."""
    d = ROOT / "clusters" / f"{cluster}-{umbrella}"
    if not d.is_dir():
        problems.append(f"{d.relative_to(ROOT)} does not exist")
        return {}
    listed = yaml.safe_load((d / "kustomization.yaml").read_text())["resources"]
    docs = [x for f in listed if (d / f).is_file() for x in yaml.safe_load_all((d / f).read_text()) if x]
    return {x["metadata"]["name"]: x for x in docs if x["kind"] == "Kustomization"}


for cluster in ("aws-0", "gcp-0"):
    tree = {u: children(cluster, u) for u in (SHARED, *PEERS, "llm-platform")}
    if set(tree[SHARED]) != {"ai-sources", "agentgateway"}:
        problems.append(f"{cluster}: {SHARED} holds {sorted(tree[SHARED])}, not ai-sources and agentgateway")
    ctrl = tree[SHARED].get("agentgateway") or {"metadata": {}, "spec": {}}
    if ctrl["spec"].get("deletionPolicy") != "Orphan":
        problems.append(f"{cluster}: agentgateway must keep deletionPolicy Orphan: deleting its CRDs deletes every gateway")
    if (ctrl["metadata"].get("annotations") or {}).get("kustomize.toolkit.fluxcd.io/prune") != "disabled":
        problems.append(f"{cluster}: agentgateway must keep the prune: disabled annotation")
    for mine, other in (PEERS, PEERS[::-1]):
        for name, ks in tree[mine].items():
            for dep in ks["spec"].get("dependsOn") or []:
                if dep["name"] in tree[other]:
                    problems.append(f"{cluster}: {mine}/{name} depends on {other}/{dep['name']}")
    for name, ks in tree["llm-platform"].items():
        for dep in ks["spec"].get("dependsOn") or []:
            if dep["name"] in ("envoy-ai-gateway", "vllm-semantic-router"):
                problems.append(f"{cluster}: llm-platform/{name} still depends on {dep['name']}")

for p in problems:
    print(f"  FAIL {p}")
print(f"ai umbrellas: {len(problems)} problem(s)")
sys.exit(1 if problems else 0)
```

Run: `python3 scripts/ci/tests/test-ai-umbrellas.py`
Expected: `ai umbrellas: 12 problem(s)`.

- [ ] **Step 2: move the files**

```bash
for c in aws-0 gcp-0; do
  N=clusters/$c-agentgateway-system; mkdir -p $N
  git mv clusters/$c-agent-platform/infrastructure-agentgateway.yaml $N/
  git mv clusters/$c-ai-gateway/flux-sources-ai.yaml clusters/$c-ai-gateway/sources $N/
  sed -i "s#clusters/$c-ai-gateway/sources#clusters/$c-agentgateway-system/sources#" $N/flux-sources-ai.yaml
  sed -i '/infrastructure-agentgateway.yaml/d' clusters/$c-agent-platform/kustomization.yaml
  sed -i '/flux-sources-ai.yaml/d' clusters/$c-ai-gateway/kustomization.yaml
  sed -i 's/- name: envoy-ai-gateway$/- name: serving-gateway/; s/- name: vllm-semantic-router$/- name: serving-gateway/' \
    clusters/$c-llm-platform/{apps-llm,tooling-promptfoo}.yaml
  cat > $N/kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

# What both ai-gateway and agent-platform need: the agentgateway controller with its CRDs,
# and the AI Flux sources. Either umbrella can be suspended alone; this one cannot.
resources:
  - flux-sources-ai.yaml
  - infrastructure-agentgateway.yaml
Y
done
```

Rewrite the header comment of both `flux-sources-ai.yaml` files: it says the child sits in the `ai-gateway` umbrella.

- [ ] **Step 3: run the test and commit**

Run: `python3 scripts/ci/tests/test-ai-umbrellas.py`
Expected: `ai umbrellas: 0 problem(s)`.

```bash
git add -A clusters scripts/ci/tests/test-ai-umbrellas.py
git commit -m "refactor(flux): move the agentgateway controller to a shared umbrella"
```

---

### Task 5: the gate, then keys, exposure and network

**Files:**
- Rewrite: `scripts/ci/flux-schema/assert-ai-gateway.py`, `scripts/ci/tests/flux-schema/test-assert-ai-gateway.py`
- Modify: `scripts/ci/flux-schema/assert-agent-gateway.py:339-341` and its test after line 263
- Create: `infrastructure/base/ai-gateway/clients/{kustomization,store,openwebui,promptfoo,smana}.yaml`, `infrastructure/base/ai-gateway/{httproute,network-policy,vmpodscrape}.yaml`, `infrastructure/{aws-0,gcp-0}/ai-gateway/`, `clusters/{aws-0,gcp-0}-ai-gateway/infrastructure-ai-gateway.yaml`
- Modify: `infrastructure/base/agentgateway/{helmrelease,network-policy}.yaml`

**Interfaces:**
- Consumes: Task 1's objects; Task 2's role `ai-gateway-keys`.
- Produces: Secret `client-<name>` in `ai-gateway`; the same key in OpenBao under `platform/ai-gateway/clients/<name>` (field `api_key`); child `serving-gateway`. <!-- pragma: allowlist secret -->

- [ ] **Step 1: write the gate's tests**

```python
#!/usr/bin/env python3
"""Tests for assert-ai-gateway.py. The compliant shape is the committed base itself; each
case breaks one thing in a copy and expects the rule that names it.

Run: python3 scripts/ci/tests/flux-schema/test-assert-ai-gateway.py
"""
import copy
import importlib.util
import pathlib
import sys

import yaml

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[3]
SUBJECT_DIR = HERE.parent.parent / "flux-schema"
sys.path.insert(0, str(SUBJECT_DIR))
spec = importlib.util.spec_from_file_location("assert_ai_gateway", SUBJECT_DIR / "assert-ai-gateway.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)

BASE = [d for f in sorted((ROOT / "infrastructure/base/ai-gateway").rglob("*.yaml"))
        for d in yaml.safe_load_all(f.read_text()) if isinstance(d, dict) and d.get("kind") != "Kustomization"]
FAILURES = []


def check(name, condition, detail=""):
    print(f"  {'ok  ' if condition else 'FAIL'} {name}{'' if condition else ' -- ' + detail}")
    if not condition:
        FAILURES.append(name)


def errors(objs):
    return [e for c in gate.CHECKS for e in c(objs)]


def get(objs, kind, name):
    return next(o for o in objs if o["kind"] == kind and o["metadata"]["name"] == name)


def broken(name, rule, change):
    objs = copy.deepcopy(BASE)
    change(objs)
    got = errors(objs)
    check(name, len(got) >= 1 and all(e.startswith(rule + ":") for e in got), f"wanted {rule}, got {got}")


def drop(kind, name):
    return lambda objs: objs.remove(get(objs, kind, name))


def traffic(objs):
    return get(objs, "AgentgatewayPolicy", "clients")["spec"]["traffic"]


def client(objs):
    return get(objs, "ExternalSecret", "client-openwebui")["spec"]


def set_entry(text):
    def change(objs):
        client(objs)["target"]["template"]["data"] = {"openwebui": text}
    return change


def fim(name):
    return {"kind": "HTTPRoute", "metadata": {"name": name, "namespace": "llm"},
            "spec": {"parentRefs": [{"name": "ai-gateway", "namespace": "ai-gateway"}],
                     "rules": [{"matches": [{"path": {"type": "Exact", "value": "/v1/completions"}}]}]}}


check("the committed base passes", errors(BASE) == [], str(errors(BASE)))
check("an empty bundle does not pass", {e[:4] for e in errors([])} == {"AIG1", "AIG2", "AIG3", "AIG4"}, str(errors([])))

listener = lambda o: get(o, "Gateway", "ai-gateway")["spec"]["listeners"][0]  # noqa: E731
broken("the Envoy class", "AIG1", lambda o: get(o, "Gateway", "ai-gateway")["spec"].update(gatewayClassName="envoy-ai-gateway"))
broken("routes from every namespace", "AIG1", lambda o: listener(o)["allowedRoutes"].update(namespaces={"from": "All"}))
broken("route kinds left to the default", "AIG1", lambda o: listener(o)["allowedRoutes"].pop("kinds"))
broken("no key policy", "AIG2", lambda o: traffic(o).pop("apiKeyAuthentication"))
broken("Permissive keys", "AIG2", lambda o: traffic(o)["apiKeyAuthentication"].update(mode="Permissive"))
broken("a bare key with no client", "AIG3", set_entry("{{ .password }}"))
broken("a key with no metadata.client", "AIG3", set_entry('{"key":"{{ .password }}"}'))
broken("a key naming another client", "AIG3", set_entry('{"key":"{{ .password }}","metadata":{"client":"smana"}}'))
broken("a literal key", "AIG3", set_entry('{"key":"sk-1","metadata":{"client":"openwebui"}}'))
broken("a key redrawn on refresh", "AIG3", lambda o: client(o).pop("refreshPolicy"))
broken("a key nobody can read", "AIG3", drop("PushSecret", "client-openwebui"))
broken("a revoked key left in the store", "AIG3", lambda o: get(o, "PushSecret", "client-openwebui")["spec"].pop("deletionPolicy"))
broken("no limit", "AIG4", lambda o: traffic(o).pop("rateLimit"))
broken("one bucket for everybody", "AIG4", lambda o: traffic(o)["rateLimit"]["conditional"][1]["policy"]["local"][0].pop("key"))
broken("tier-frontier's own limit gone", "AIG4", lambda o: traffic(o)["rateLimit"]["conditional"].pop(0))
broken("a prompt in the access log", "AIG5", lambda o: get(o, "AgentgatewayPolicy", "frontend")["spec"]["frontend"]
       ["accessLog"]["attributes"]["add"].append({"name": "p", "expression": "llm.prompt"}))
broken("a hosted model with no price", "AIG6", lambda o: get(o, "AgentgatewayModel", "tier-frontier")["spec"]
       ["policies"]["transformations"][0].update(expression='"glm-0"'))
broken("two owners of /v1/completions", "AIG7", lambda o: o.extend([fim("a"), fim("b")]))
broken("the agents' gateway named", "AIG8", lambda o: get(o, "VMPodScrape", "ai-gateway")["spec"]
       .update(namespaceSelector={"matchNames": ["agent-gateway"]}))
one = copy.deepcopy(BASE) + [fim("a")]
check("one owner of /v1/completions passes", errors(one) == [], str(errors(one)))

print("all passed" if not FAILURES else f"{len(FAILURES)} failed: {', '.join(FAILURES)}")
sys.exit(1 if FAILURES else 0)
```

- [ ] **Step 2: write the gate**

```python
#!/usr/bin/env python3
"""Gate the rendered bundle on ai-gateway invariants that span objects.

Every object below is valid alone; breaking a rule leaves the gateway serving, but wrong.

  AIG1  One Gateway ai-gateway/ai-gateway of class agentgateway, one listener on 8080,
        admitting AgentgatewayModel and HTTPRoute from ai-gateway and llm only.
  AIG2  A policy on the whole Gateway demands an API key: mode Strict, Secrets by label.
  AIG3  Every key Secret holds one JSON entry naming its own client, drawn once, and is
        copied to ai-gateway/clients/<client>. Without metadata.client the limit's key
        fails to evaluate and all such clients share one bucket.
  AIG4  Token limits are local, hourly and keyed on apiKey.client; tier-frontier has its
        own, and the last entry has no condition.
  AIG5  No log, metric or trace attribute reads a prompt, an answer or a body.
  AIG6  Hosted models live in ai-gateway, and the name they send has a price.
  AIG7  At most one HTTPRoute claims /v1/completions: the path carries no model, so a
        second claim's autocomplete would be answered by the first one's model.
  AIG8  Nothing in ai-gateway names the agents' gateway namespace.

Usage: assert-ai-gateway.py [BUNDLE_DIR]    (default .bundle)
Exit:  0 clean, 1 violations (each printed), 2 bundle missing.
"""
import json
import pathlib
import re
import sys

import yaml

from yamlcompat import YAML_LOADER

NS = NAME = "ai-gateway"
CLASS = "agentgateway"
KEY_LABEL = {"ai-gateway.ogenki.io/api-key": "true"}
CLIENT_KEY = "apiKey.client"  # pragma: allowlist secret
HOSTED_LIMIT = 'llm.requestModel == "tier-frontier"'
CONTENT = re.compile(r"llm\.(prompt|completion)|request\.body|response\.body|\bmessages\b|\binput\b")
MODEL_LITERAL = re.compile(r'^"([^"]+)"$')


def meta(obj):
    return obj.get("metadata") or {}


def spec_of(obj):
    return obj.get("spec") or {}


def ref(obj):
    return f"{obj.get('kind')} {meta(obj).get('namespace', '')}/{meta(obj).get('name', '')}"


def load_objects(bundle_dir):
    objs = []
    for path in sorted(pathlib.Path(bundle_dir).glob("*.yaml")):
        for doc in yaml.load_all(path.read_text(), Loader=YAML_LOADER):
            if isinstance(doc, dict) and doc.get("kind"):
                objs.append(doc)
    return objs


def of(objs, kind, namespace=NS):
    return [o for o in objs if o.get("kind") == kind and namespace in (None, meta(o).get("namespace"))]


def on_gateway(refs, own_ns):
    return any(r.get("name") == NAME and r.get("kind", "Gateway") == "Gateway"
               and (r.get("namespace") or own_ns) == NS for r in refs or [])


def gateway_policies(objs):
    """Policies on the whole Gateway: one with a sectionName covers a listener only."""
    return [p for p in of(objs, "AgentgatewayPolicy")
            if any(t.get("kind") == "Gateway" and t.get("name") == NAME and not t.get("sectionName")
                   for t in spec_of(p).get("targetRefs") or [])]


def check_gateway(objs):
    gws = [g for g in of(objs, "Gateway") if meta(g).get("name") == NAME]
    if not gws:
        return ["AIG1: no Gateway ai-gateway/ai-gateway in the bundle (a layout regression, not compliance)"]
    out = []
    for g in gws:
        if spec_of(g).get("gatewayClassName") != CLASS:
            out.append(f"AIG1: {ref(g)} is of class {spec_of(g).get('gatewayClassName')}, not {CLASS}")
        listeners = spec_of(g).get("listeners") or []
        if [lst.get("port") for lst in listeners] != [8080]:
            out.append(f"AIG1: {ref(g)} must have one listener, on 8080")
        for lst in listeners:
            allowed = lst.get("allowedRoutes") or {}
            if {k.get("kind") for k in allowed.get("kinds") or []} != {"AgentgatewayModel", "HTTPRoute"}:
                out.append(f"AIG1: {ref(g)} must admit AgentgatewayModel and HTTPRoute, and name them")
            ns = allowed.get("namespaces") or {}
            exprs = (ns.get("selector") or {}).get("matchExpressions") or []
            if ns.get("from") != "Selector" or [(e.get("key"), e.get("operator"), sorted(e.get("values") or []))
                                                for e in exprs] != [("kubernetes.io/metadata.name", "In", [NS, "llm"])]:
                out.append(f"AIG1: {ref(g)} must admit routes from {NS} and llm only")
    return out


def check_keys_required(objs):
    auth = [(p, (spec_of(p).get("traffic") or {}).get("apiKeyAuthentication")) for p in gateway_policies(objs)]
    auth = [(p, a) for p, a in auth if a]
    if not auth:
        return ["AIG2: no policy on the whole Gateway demands an API key"]
    out = []
    for p, a in auth:
        if a.get("mode") != "Strict":
            out.append(f"AIG2: {ref(p)} apiKeyAuthentication.mode must be written Strict, got {a.get('mode')}")
        if (a.get("secretSelector") or {}).get("matchLabels") != KEY_LABEL:
            out.append(f"AIG2: {ref(p)} must select key Secrets by {KEY_LABEL}")
    return out


def check_key_secrets(objs):
    out, clients = [], {}
    pushes = {((spec_of(p).get("selector") or {}).get("secret") or {}).get("name"): p for p in of(objs, "PushSecret")}
    for es in of(objs, "ExternalSecret"):
        target = spec_of(es).get("target") or {}
        template = target.get("template") or {}
        if ((template.get("metadata") or {}).get("labels") or {}) != KEY_LABEL:
            continue
        data = template.get("data") or {}
        try:
            (entry, text), = data.items()
            body = json.loads(text.replace("{{ .password }}", "k"))
            client = body["metadata"]["client"]
            if body["key"] != "k" or client != entry:
                raise ValueError
        except (ValueError, KeyError, TypeError):
            out.append(f"AIG3: {ref(es)} must hold one JSON entry with a generated key and metadata.client "
                       "equal to the entry's name")
            continue
        clients[client] = clients.get(client, set()) | {meta(es).get("name")}
        if spec_of(es).get("refreshPolicy") != "CreatedOnce":
            out.append(f"AIG3: {ref(es)} must set refreshPolicy CreatedOnce, or each refresh locks {client} out")
        push = pushes.get(target.get("name"))
        keys = [((d.get("match") or {}).get("remoteRef") or {}).get("remoteKey")
                for d in spec_of(push or {}).get("data") or []]
        if keys != [f"{NS}/clients/{client}"]:
            out.append(f"AIG3: {ref(es)} is not copied to {NS}/clients/{client}, so its owner cannot read it")
        elif spec_of(push).get("deletionPolicy") != "Delete":
            out.append(f"AIG3: {ref(push)} must set deletionPolicy Delete, or a revoked key stays in the store")
    out += [f"AIG3: client {c} has several keys: {', '.join(sorted(n))}" for c, n in clients.items() if len(n) > 1]
    return out if clients else out + ["AIG3: no client key in the bundle"]


def check_limits(objs):
    limits = [(p, (spec_of(p).get("traffic") or {}).get("rateLimit")) for p in gateway_policies(objs)]
    limits = [(p, r) for p, r in limits if r]
    if not limits:
        return ["AIG4: no policy on the whole Gateway sets a token limit"]
    out = []
    for p, r in limits:
        entries = r.get("conditional") or []
        if [e.get("condition") for e in entries] != [HOSTED_LIMIT, None]:
            out.append(f"AIG4: {ref(p)} must hold two limits: {HOSTED_LIMIT}, then one with no condition")
        for e in entries or [{"policy": r}]:
            policy = e.get("policy") or {}
            if policy.get("global"):
                out.append(f"AIG4: {ref(p)} uses a rate-limit server; ai-gateway's limits are local")
            for rule in policy.get("local") or [{}]:
                if rule.get("key") != CLIENT_KEY or rule.get("unit") != "Hours" or not rule.get("tokens"):
                    out.append(f"AIG4: {ref(p)} limit {rule} must count tokens per hour, keyed on {CLIENT_KEY}")
    return out


def check_no_content(objs):
    out = []
    for p in of(objs, "AgentgatewayPolicy"):
        frontend = spec_of(p).get("frontend") or {}
        for where in ("accessLog", "metrics", "tracing"):
            for a in ((frontend.get(where) or {}).get("attributes") or {}).get("add") or []:
                if CONTENT.search(a.get("expression", "")):
                    out.append(f"AIG5: {ref(p)} {where} attribute {a.get('name')} records content: {a['expression']}")
    return out


def check_hosted_models(objs):
    catalog = next((json.loads(c["data"]["catalog.json"]) for c in of(objs, "ConfigMap")
                    if meta(c).get("name") == "ai-gateway-model-catalog"), {"providers": {}})
    out = []
    for m in of(objs, "AgentgatewayModel", None):
        s = spec_of(m)
        if not on_gateway(s.get("parentRefs"), meta(m).get("namespace")) or not s.get("provider"):
            continue
        if (s.get("custom") or {}).get("backendRef"):
            continue
        if meta(m).get("namespace") != NS:
            out.append(f"AIG6: {ref(m)} is a hosted model outside {NS}")
        sent = next((t.get("expression", "") for t in (s.get("policies") or {}).get("transformations") or []
                     if t.get("field") == "model"), f'"{(s.get("match") or {}).get("model") or meta(m).get("name")}"')
        name = MODEL_LITERAL.match(sent)
        provider = (s.get("custom") or {}).get("providerOverride") or ""
        if not name or name.group(1) not in ((catalog["providers"].get(provider) or {}).get("models") or {}):
            out.append(f"AIG6: {ref(m)} sends model {sent}, which has no {provider or 'custom'} price: "
                       "its spend would count as $0")
    return out


def check_completions(objs):
    claims = sorted({ref(r) for r in of(objs, "HTTPRoute", None)
                     if on_gateway(spec_of(r).get("parentRefs"), meta(r).get("namespace"))
                     and any((m.get("path") or {}).get("value") == "/v1/completions"
                             for rule in spec_of(r).get("rules") or [] for m in rule.get("matches") or [])})
    return [f"AIG7: /v1/completions is claimed by {', '.join(claims)}; it can serve one model"] if len(claims) > 1 else []


def check_independence(objs):
    return [f"AIG8: {ref(o)} names agent-gateway; the two gateways share the controller only"
            for o in objs if meta(o).get("namespace") == NS and re.search(r'"agent-gateway"', json.dumps(o, default=str))]


CHECKS = [check_gateway, check_keys_required, check_key_secrets, check_limits, check_no_content,
          check_hosted_models, check_completions, check_independence]


def main(argv):
    bundle = pathlib.Path(argv[0] if argv else ".bundle")
    if not bundle.is_dir():
        print(f"error: bundle directory {bundle} not found; run render-bundle.py first", file=sys.stderr)
        return 2
    objs = load_objects(bundle)
    # A base and its overlays are all in the bundle: report one defect once.
    errors = list(dict.fromkeys(e for check in CHECKS for e in check(objs)))
    for error in errors:
        print(f"FAIL {error}", file=sys.stderr)
    print(f"ai-gateway invariants: {len(CHECKS)} checks, {len(errors)} violations")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
```

- [ ] **Step 3: run the tests and see them fail.** The gate imports the host's `yamlcompat`, so it runs in the composite. Note: `test-assert-ai-gateway.py` indexes `client-openwebui` and `VMPodScrape/ai-gateway` in its mutation cases, so running it now fails with missing client/scrape objects (`StopIteration`) until Steps 5 and 8 are written; re-run after Steps 5 & 8 (and in Step 12) for the full suite.

Run: `./scripts/ci/host-profile.sh && python3 .composite/scripts/ci/tests/flux-schema/test-assert-ai-gateway.py`
Expected (before Steps 5 & 8): `FAIL the committed base passes -- ['AIG3: no client key in the bundle']`, followed by `StopIteration` on the missing `client-openwebui` / `VMPodScrape` objects.

- [ ] **Step 4: the key store**, `clients/store.yaml`

```yaml
# The only identity that writes client keys, and only under platform/ai-gateway/clients/
# (host policy ai-gateway-keys.hcl). Any other store on this platform is read-only.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ai-gateway-keys
  namespace: ai-gateway
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: openbao-ca
  namespace: ai-gateway
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: clustersecretstore
  target:
    name: openbao-ca
    creationPolicy: Owner
    deletionPolicy: Retain
  data:
    - secretKey: ca.crt  # pragma: allowlist secret
      remoteRef:
        key: certificates/${private_domain_name}/ca-chain
        property: ca
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: ai-gateway-keys
  namespace: ai-gateway
spec:
  provider:
    vault:
      server: "https://openbao.security.svc.cluster.local:8200"
      path: "platform"
      version: "v2"
      caProvider:
        type: Secret
        name: openbao-ca
        key: ca.crt
      auth:
        jwt:
          path: "jwt/${cluster_name}"
          role: "ai-gateway-keys"
          kubernetesServiceAccountToken: # pragma: allowlist secret
            serviceAccountRef:
              name: ai-gateway-keys
            audiences:
              - openbao
---
# Stateless: each ExternalSecret that names it draws its own value.
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: client-key
  namespace: ai-gateway
spec:
  length: 48
  symbols: 0
  noUpper: false
  allowRepeat: true
```

- [ ] **Step 5: the first client**, `clients/openwebui.yaml`

```yaml
# One client of ai-gateway. Revoke: delete this file and its line in kustomization.yaml.
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: client-openwebui
  namespace: ai-gateway
spec:
  # Any other policy draws a new key on each refresh and locks the client out.
  refreshPolicy: CreatedOnce
  target:
    name: client-openwebui
    creationPolicy: Owner
    template:
      type: Opaque
      metadata:
        labels:
          ai-gateway.ogenki.io/api-key: "true"
      data:
        openwebui: '{"key":"{{ .password }}","metadata":{"client":"openwebui"}}'
  dataFrom:
    - sourceRef:
        generatorRef:
          apiVersion: generators.external-secrets.io/v1alpha1
          kind: Password
          name: client-key
---
apiVersion: external-secrets.io/v1alpha1
kind: PushSecret
metadata:
  name: client-openwebui
  namespace: ai-gateway
spec:
  refreshInterval: 1h
  deletionPolicy: Delete
  secretStoreRefs:
    - kind: SecretStore
      name: ai-gateway-keys
  selector:
    secret:
      name: client-openwebui
  template:
    engineVersion: v2
    data:
      api_key: '{{ (index . "openwebui" | fromJson).key }}'
  data:
    - match:
        secretKey: api_key  # pragma: allowlist secret
        remoteRef:
          remoteKey: ai-gateway/clients/openwebui
          property: api_key
```

Set `template.engineVersion: v2` explicitly on every `PushSecret` (the `sed` loop below carries it to `promptfoo` and `smana`), and verify the `PushSecret` schema against the External Secrets CRD (`validate-manifests.sh` / `task check`).

Then the other two and the list:

```bash
cd infrastructure/base/ai-gateway/clients
for c in promptfoo smana; do sed "s/openwebui/$c/g" openwebui.yaml > $c.yaml; done
cat > kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

# One file per person or tool. Adding a client is one file and one line here.
resources:
  - store.yaml
  - openwebui.yaml
  - promptfoo.yaml
  - smana.yaml
Y
cd -
```

- [ ] **Step 6: exposure**, `httproute.yaml`

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: ai-gateway
  namespace: ai-gateway
spec:
  parentRefs:
    - name: platform-tailscale-general
      namespace: infrastructure
  hostnames:
    - "llm.${private_domain_name}"
  rules:
    - backendRefs:
        - name: ai-gateway
          port: 8080
      # Here and not in AgentgatewayPolicy: its traffic.timeouts applies to HTTPRoutes
      # only, and a model attached to the Gateway has none.
      timeouts:
        request: 600s
```

- [ ] **Step 7: network**, `network-policy.yaml`

```yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: default-deny
  namespace: ai-gateway
spec:
  endpointSelector: {}
  ingress:
    - {}
  egress:
    - {}
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: ai-gateway-data-plane
  namespace: ai-gateway
spec:
  endpointSelector:
    matchLabels:
      gateway.networking.k8s.io/gateway-name: ai-gateway
  ingress:
    # platform-tailscale-general, Cilium's own Envoy.
    - fromEntities:
        - ingress
      toPorts:
        - ports:
            - port: "8080"
              protocol: TCP
    - fromEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: apps
            app.kubernetes.io/name: xplane-openwebui
        - matchLabels:
            io.kubernetes.pod.namespace: promptfoo
            app.kubernetes.io/name: promptfoo
      toPorts:
        - ports:
            - port: "8080"
              protocol: TCP
    - fromEntities:
        - host
      toPorts:
        - ports:
            - port: "15021"
              protocol: TCP
    - fromEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: observability
            app.kubernetes.io/name: vmagent
      toPorts:
        - ports:
            - port: "15020"
              protocol: TCP
  egress:
    - toEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: kube-system
            k8s-app: kube-dns
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
            - port: "53"
              protocol: TCP
          rules:
            dns:
              - matchPattern: "*"
    - toEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: agentgateway-system
            app.kubernetes.io/name: agentgateway
      toPorts:
        - ports:
            - port: "9978"
              protocol: TCP
    - toEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: llm
      toPorts:
        - ports:
            - port: "8000"
              protocol: TCP
    - toFQDNs:
        - matchName: api.z.ai
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
```

- [ ] **Step 8: scrape**, `vmpodscrape.yaml`

```yaml
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMPodScrape
metadata:
  name: ai-gateway
  namespace: ai-gateway
spec:
  selector:
    matchLabels:
      gateway.networking.k8s.io/gateway-name: ai-gateway
  namespaceSelector:
    matchNames:
      - ai-gateway
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      # KEDA wakes a stopped model on this series, so the scrape bounds the wake-up delay.
      interval: 15s
      relabelConfigs:
        - targetLabel: job
          replacement: ai-gateway
```

Add `clients`, `httproute.yaml`, `network-policy.yaml` and `vmpodscrape.yaml` to the base `kustomization.yaml`.

- [ ] **Step 9: let the controller serve the namespace.** In `infrastructure/base/agentgateway/helmrelease.yaml`:

```yaml
    rbac:
      gatewayNamespaces:
        - agent-gateway
        - ai-gateway
```

In `network-policy.yaml`, policy `agentgateway-controller`, in the `fromEndpoints` list that opens 9978:

```yaml
        # The human gateway (../ai-gateway).
        - matchLabels:
            io.kubernetes.pod.namespace: ai-gateway
            gateway.networking.k8s.io/gateway-name: ai-gateway
```

- [ ] **Step 10: overlays and the Flux child**

```bash
mkdir -p infrastructure/aws-0/ai-gateway infrastructure/gcp-0/ai-gateway
cat > infrastructure/aws-0/ai-gateway/kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - ../../base/ai-gateway
Y
cp security/gcp-0/agent-secrets/openbao-ca-patch.yaml infrastructure/gcp-0/ai-gateway/
cat > infrastructure/gcp-0/ai-gateway/kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - ../../base/ai-gateway
patches:
  - path: openbao-ca-patch.yaml
    target:
      group: external-secrets.io
      kind: ExternalSecret
      name: openbao-ca
Y
for pair in aws-0:eks-aws-0-vars gcp-0:gke-gcp-0-vars; do c=${pair%%:*}
cat > clusters/$c-ai-gateway/infrastructure-ai-gateway.yaml <<Y
---
# The human and system gateway. Named serving-gateway: the umbrella is already ai-gateway.
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: serving-gateway
  namespace: flux-system
spec:
  prune: true
  interval: 10m0s
  retryInterval: 30s
  timeout: 5m0s
  path: ./infrastructure/$c/ai-gateway
  sourceRef:
    kind: OCIRepository
    name: ai-native-ref
  dependsOn:
    - name: agentgateway
    - name: security-openbao
  postBuild:
    substituteFrom:
      - kind: ConfigMap
        name: ${pair##*:}
  healthChecks:
    - apiVersion: apps/v1
      kind: Deployment
      name: ai-gateway
      namespace: ai-gateway
Y
sed -i 's/^resources:$/&\n  - infrastructure-ai-gateway.yaml/' clusters/$c-ai-gateway/kustomization.yaml; done
```

- [ ] **Step 11: keep the agents' gate to the agents' gateways.** It fails any agentgateway Gateway it has no profile for. First the test, after line 263 of `test-assert-agent-gateway.py`:

```python
got = gate.run(compliant() + [obj("Gateway", "ai-gateway", "ai-gateway", {"gatewayClassName": "agentgateway"},
                                  api="gateway.networking.k8s.io/v1")])
check("the human gateway is assert-ai-gateway.py's to judge", got == [], f"got {got}")
```

Run: `./scripts/ci/host-profile.sh && python3 .composite/scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | grep -A1 'human gateway'`
Expected: `FAIL … no entry in PROFILES`. Then in the gate:

```python
# The human gateway: other clients, other rules, judged by assert-ai-gateway.py.
ELSEWHERE = {("ai-gateway", "ai-gateway")}


def gateways(objs):
    """(Gateway, Profile or None) for every Gateway of class agentgateway this gate judges."""
    return [(g, PROFILES.get(key(g))) for g in kind(objs, "Gateway")
            if spec_of(g).get("gatewayClassName") == CLASS and key(g) not in ELSEWHERE]
```

- [ ] **Step 12: run both gates' tests and commit**

Run: `./scripts/ci/host-profile.sh && for t in ai agent; do python3 .composite/scripts/ci/tests/flux-schema/test-assert-$t-gateway.py | tail -1; done`
Expected: `all passed` twice.

```bash
git add -A && git commit -m "feat(ai-gateway): give each client its own key and gate the gateway's invariants"
```

---

### Task 6: prices and the spending alert

**Files:**
- Move: `infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml` to `infrastructure/base/ai-gateway/vmrule.yaml`
- Modify: `scripts/ci/gen-prices.py`, `scripts/ci/tests/{test-gen-prices.py,test-agent-cost-rules.sh,test-agent-prices.sh}`, both `kustomization.yaml`

**Interfaces:**
- Consumes: ConfigMap name `ai-gateway-model-catalog` from Task 1.
- Produces: `gen.SERVING_CATALOG`, `gen.SERVING_PARAMETERS`, `gen.CATALOGS`; alert `HostedModelSpendHigh`.

- [ ] **Step 1: change the tests first.** Apply these two diffs:

```diff
--- a/scripts/ci/tests/test-agent-cost-rules.sh
+++ b/scripts/ci/tests/test-agent-cost-rules.sh
@@ -21,3 +21,3 @@ def alert(rel, group_name, name):
 near = alert("observability/base/agent-platform/vmrule-platform.yaml", "agent-platform", "AnthropicFleetNearCap")
-frontier = alert("infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml", "llm-gateway-budgets", "FrontierSpendGuardTripped")
+hosted = alert("infrastructure/base/ai-gateway/vmrule.yaml", "llm-gateway-budgets", "HostedModelSpendHigh")
 threshold = " > 13.6"
@@ -26,3 +26,3 @@ if not near["expr"].endswith(threshold):
 fleet = {"record": "test:anthropic_fleet:usd24h", "expr": near["expr"][:-len(threshold)]}
-yaml.safe_dump({"groups": [{"name": "platform-cost-alerts", "rules": [near, frontier, fleet]}]},
+yaml.safe_dump({"groups": [{"name": "platform-cost-alerts", "rules": [near, hosted, fleet]}]},
                open(os.path.join(out, "rules.yaml"), "w"), sort_keys=False)
@@ -53,11 +53,20 @@ tests:
     input_series:
-      - {series: 'gen_ai_client_token_usage_sum{namespace="agent-gateway", gen_ai_original_model="claude-opus-5-5", gen_ai_token_type="input"}', values: '0+1000000x40'}
+      - {series: 'agentgateway_gen_ai_client_cost_usd_total{namespace="agent-gateway", client="alice"}', values: '0+2x40'}
     alert_rule_test:
-      - {eval_time: 30m, alertname: FrontierSpendGuardTripped, exp_alerts: []}
+      - {eval_time: 30m, alertname: HostedModelSpendHigh, exp_alerts: []}
   - interval: 1m
     input_series:
-      - {series: 'gen_ai_client_token_usage_sum{namespace="envoy-gateway-system", gen_ai_original_model="claude-opus-5-5", gen_ai_token_type="input"}', values: '0+1000000x40'}
+      - {series: 'agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway", client="alice"}', values: '0+1x40'}
+      - {series: 'agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway", client="bob"}', values: '0+1x40'}
     alert_rule_test:
+      - {eval_time: 10m, alertname: HostedModelSpendHigh, exp_alerts: []}
       - eval_time: 30m
-        alertname: FrontierSpendGuardTripped
+        alertname: HostedModelSpendHigh
         exp_alerts: [{exp_labels: {severity: warning, component: ai}}]
+  - interval: 1m
+    input_series:
+      - {series: 'agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway", client="alice"}', values: '35x40'}
+    alert_rule_test:
+      - eval_time: 10m
+        alertname: HostedModelSpendHigh
+        exp_alerts: [{exp_labels: {severity: warning, component: ai}}]
--- a/scripts/ci/tests/test-gen-prices.py
+++ b/scripts/ci/tests/test-gen-prices.py
@@ -73,3 +73,3 @@ def tree():
         root = pathlib.Path(d)
-        for rel in (gen.FACTORY, gen.RULES, gen.CATALOG, gen.PARAMETERS):
+        for rel in (gen.FACTORY, gen.RULES, gen.CATALOG, gen.PARAMETERS, gen.SERVING_CATALOG, gen.SERVING_PARAMETERS):
             (root / rel).parent.mkdir(parents=True, exist_ok=True)
@@ -210,2 +210,12 @@ with tree() as t:

+print("ai-gateway's own catalog")
+with tree() as t:
+    ours, theirs = (yaml.safe_load((t / p).read_text()) for p in (gen.SERVING_CATALOG, gen.CATALOG))
+    check("it holds the same prices in its own namespace",
+          ours["data"] == theirs["data"] and ours["metadata"] == {"name": "ai-gateway-model-catalog", "namespace": "ai-gateway"},
+          str(ours["metadata"]))
+    replace(t, gen.SERVING_PARAMETERS, "name: ai-gateway-model-catalog", "name: agent-model-catalog")
+    code, out = run(t)
+    check("parameters.yaml loading another catalog fails", code == 1 and gen.SERVING_PARAMETERS.as_posix() in out, out)
+
 print("parity")
```

Run: `python3 scripts/ci/tests/test-gen-prices.py`
Expected: `AttributeError: module 'gen_prices' has no attribute 'SERVING_CATALOG'`.

- [ ] **Step 2: move the rules and render two catalogs**

```bash
git mv infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml infrastructure/base/ai-gateway/vmrule.yaml
sed -i '/vmrule-llm-gateway.yaml/d' infrastructure/base/llm-gateway/kustomization.yaml
sed -i '0,/^  name: llm-gateway$/s//  name: ai-gateway/' infrastructure/base/ai-gateway/vmrule.yaml
echo '  - vmrule.yaml' >> infrastructure/base/ai-gateway/kustomization.yaml
sed -i 's#infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml#infrastructure/base/ai-gateway/vmrule.yaml#' scripts/ci/tests/test-agent-prices.sh
```

```diff
--- a/scripts/ci/gen-prices.py
+++ b/scripts/ci/gen-prices.py
@@ -41,3 +41,3 @@ import yaml
 FACTORY = pathlib.PurePosixPath("tooling/base/agent-factory/resources/factory.yaml")
-RULES = pathlib.PurePosixPath("infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml")
+RULES = pathlib.PurePosixPath("infrastructure/base/ai-gateway/vmrule.yaml")
 CATALOG = pathlib.PurePosixPath("infrastructure/base/agent-gateway/model-catalog.yaml")
@@ -47,2 +47,7 @@ PARAMETERS = pathlib.PurePosixPath("infrastructure/base/agent-gateway/parameters
 CATALOG_NAMESPACE = "agent-gateway"
+# ai-gateway's own copy: a catalog is read from the Gateway's namespace, and the two gateways share nothing.
+SERVING_CATALOG = pathlib.PurePosixPath("infrastructure/base/ai-gateway/model-catalog.yaml")
+SERVING_PARAMETERS = pathlib.PurePosixPath("infrastructure/base/ai-gateway/parameters.yaml")
+CATALOGS = ((CATALOG, CATALOG_NAME, CATALOG_NAMESPACE, PARAMETERS),
+            (SERVING_CATALOG, "ai-gateway-model-catalog", "ai-gateway", SERVING_PARAMETERS))
 # The provider key agentgateway looks a model up under, by the model name's family.
@@ -97,3 +102,3 @@ def provider_of(model):

-def catalog_file(prices):
+def catalog_file(prices, name, namespace):
     """The ConfigMap file: the overlay catalog.json rendered from meter.prices."""
@@ -107,3 +112,3 @@ def catalog_file(prices):
             "apiVersion: v1\nkind: ConfigMap\nmetadata:\n"
-            f"  name: {CATALOG_NAME}\n  namespace: {CATALOG_NAMESPACE}\n"
+            f"  name: {name}\n  namespace: {namespace}\n"
             "data:\n  catalog.json: |\n" + "".join(f"    {line}\n" for line in body.splitlines()))
@@ -112,12 +117,14 @@ def catalog_file(prices):
 def catalog_link_errors(root):
-    """The Gateway's AgentgatewayParameters must load the ConfigMap and key this file generates: a rename on
+    """Each Gateway's AgentgatewayParameters must load the ConfigMap and key this file generates: a rename on
     one side prices every response at $0 live, and no other offline check would see it."""
-    docs = [d for d in yaml.safe_load_all((root / PARAMETERS).read_text()) if isinstance(d, dict)]
-    sources = [src for d in docs for src in ((((d.get("spec") or {}).get("modelCatalog") or {}).get("sources")) or [])]
-    refs = [src.get("configMap") or {} for src in sources]
-    if not any(r.get("name") == CATALOG_NAME and r.get("key", CATALOG_KEY) == CATALOG_KEY for r in refs):
-        got = ", ".join(f"{r.get('name')}/{r.get('key', CATALOG_KEY)}" for r in refs) or "no source"
-        return [f"{PARAMETERS}: spec.modelCatalog.sources holds {got}, not the generated ConfigMap "
-                f"{CATALOG_NAME} key {CATALOG_KEY} ({CATALOG})"]
-    return []
+    errors = []
+    for catalog, name, _, parameters in CATALOGS:
+        docs = [d for d in yaml.safe_load_all((root / parameters).read_text()) if isinstance(d, dict)]
+        sources = [src for d in docs for src in ((((d.get("spec") or {}).get("modelCatalog") or {}).get("sources")) or [])]
+        refs = [src.get("configMap") or {} for src in sources]
+        if not any(r.get("name") == name and r.get("key", CATALOG_KEY) == CATALOG_KEY for r in refs):
+            got = ", ".join(f"{r.get('name')}/{r.get('key', CATALOG_KEY)}" for r in refs) or "no source"
+            errors.append(f"{parameters}: spec.modelCatalog.sources holds {got}, not the generated ConfigMap "
+                          f"{name} key {CATALOG_KEY} ({catalog})")
+    return errors

@@ -209,3 +216,3 @@ def render(root):
                       "mapping, or no final newline?): write it as a block, or delete it and run --write"]
-    return {RULES: spliced, CATALOG: catalog_file(prices)}, []
+    return {RULES: spliced, **{path: catalog_file(prices, name, ns) for path, name, ns, _ in CATALOGS}}, []

@@ -230,3 +237,3 @@ def main(argv):
     if not drift:
-        print(f"gen-prices: {RULES} group {GROUP} is meter.prices' rendering, and so is {CATALOG}")
+        print(f"gen-prices: {RULES} group {GROUP} is meter.prices' rendering, and so are the {len(CATALOGS)} catalogs")
         return 0
```

- [ ] **Step 3: replace the alert.** In `vmrule.yaml`, the group after the generated one becomes:

```yaml
    - name: llm-gateway-budgets
      rules:
        - alert: HostedModelSpendHigh
          # Only hosted models have a price, so this is the hosted spend. 34 USD is the
          # former guard, 20M tokens a day, at the 1.70 USD per million the budgets assume.
          # The gateway's own limits are hourly and per replica: this is the daily signal.
          # Matches AnthropicFleetNearCap so the first sample of a lazily-created counter is not dropped.
          expr: |
            sum(
              (
                max_over_time(agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway"}[24h])
                unless agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway"} offset 24h
              )
              or increase(agentgateway_gen_ai_client_cost_usd_total{namespace="ai-gateway"}[24h])
            ) > 34
          for: 5m
          labels:
            severity: warning
            component: ai
          annotations:
            summary: "Hosted model spend through ai-gateway passed 34 USD in 24h"
            description: |
              {{ $value }} USD in the last 24 hours. Split it by the `client` label of
              agentgateway_gen_ai_client_cost_usd_total, then lower that client's limit in
              infrastructure/base/ai-gateway/policy.yaml or delete its file under clients/.
```

- [ ] **Step 4: generate, test, commit**

Run: `python3 scripts/ci/gen-prices.py --write && python3 scripts/ci/tests/test-gen-prices.py | tail -1 && bash scripts/ci/tests/test-agent-cost-rules.sh`
Expected: `… and so are the 2 catalogs` (or `wrote …`), `all passed`, `SUCCESS`.

```bash
git add -A && git commit -m "feat(ai-gateway): price hosted calls and alert on their daily cost"
```

---

### Task 7: dashboards and gateway alerts

**Files:**
- Create: `scripts/ci/tests/test-ai-gateway-telemetry.sh`
- Modify: `apps/base/ai/llm/{grafana-dashboard,grafana-dashboard-gateway,vmrule-llm-slo}.yaml`

**Interfaces:**
- Consumes: labels `client`, `requested_model`, `backend`, `status`; job `ai-gateway`.
- Produces: records `gateway:request_rate:served_15m`, `gateway:error_ratio:served_15m`, `gateway:error_ratio:requested_15m`.

- [ ] **Step 1: write the failing test**

```bash
#!/usr/bin/env bash
# requires: promtool python3
# ai-gateway's alerts, evaluated, and its queries: Maku's gateways emit the same
# agentgateway_* names, so a query with no namespace mixes the agents' traffic in.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
python3 -c 'import yaml' 2>/dev/null || { echo "SKIP: pyyaml not installed"; exit 77; }
tmp="$(mktemp -d)"
ROOT="$ROOT" OUT="$tmp" python3 - <<'PY' || exit 1
import os, pathlib, re, sys, yaml
llm, out = pathlib.Path(os.environ["ROOT"]) / "apps/base/ai/llm", pathlib.Path(os.environ["OUT"])
bad = []
for f in ("grafana-dashboard.yaml", "grafana-dashboard-gateway.yaml", "vmrule-llm-slo.yaml"):
    text = "\n".join(l for l in (llm / f).read_text().splitlines() if not l.lstrip().startswith("#")).replace('\\"', '"')
    if re.search(r"(?<!agentgateway_)gen_ai_(client|server)_|envoy_cluster|envoy-gateway-system", text):
        bad.append(f"{f}: still reads the Envoy stack's metrics")
    for m in re.finditer(r"\bagentgateway_[a-z_]+(\{[^}]*\})?", text):
        if 'namespace="ai-gateway"' not in (m.group(1) or ""):
            bad.append(f"{f}: {m.group(0)[:80]} does not name ai-gateway's namespace")
if bad:
    sys.exit("\n".join(f"FAIL {b}" for b in bad))
group = next(g for d in yaml.safe_load_all((llm / "vmrule-llm-slo.yaml").read_text()) if d
             for g in d["spec"]["groups"] if g["name"] == "llm-gateway-slo")
for r in group["rules"]:
    r.pop("annotations", None)
(out / "rules.yaml").write_text(yaml.safe_dump({"groups": [group]}, sort_keys=False))
PY
cat >"$tmp/tests.yaml" <<'EOF_TESTS'
rule_files: [rules.yaml]
evaluation_interval: 1m
tests:
  # A canary that fails a quarter of its requests. Its base must stay silent.
  - interval: 1m
    input_series:
      - {series: 'agentgateway_requests_total{namespace="ai-gateway", protocol="llm", requested_model="qwen", backend="base", status="200"}', values: '0+90x60'}
      - {series: 'agentgateway_requests_total{namespace="ai-gateway", protocol="llm", requested_model="qwen", backend="lora", status="200"}', values: '0+9x60'}
      - {series: 'agentgateway_requests_total{namespace="ai-gateway", protocol="llm", requested_model="qwen", backend="lora", status="500"}', values: '0+3x60'}
    alert_rule_test:
      - eval_time: 45m
        alertname: AIGatewayCanaryErrorRateRegression
        exp_alerts: [{exp_labels: {severity: warning, component: llm-platform, requested_model: qwen, backend: lora}}]
      - {eval_time: 45m, alertname: AIGatewayHighErrorRate, exp_alerts: []}
  # A model at zero answers 503 while it wakes: by design, not an incident.
  - interval: 1m
    input_series:
      - {series: 'agentgateway_requests_total{namespace="ai-gateway", protocol="llm", requested_model="qwen", backend="base", status="503"}', values: '0+5x60'}
    alert_rule_test:
      - {eval_time: 45m, alertname: AIGatewayHighErrorRate, exp_alerts: []}
  # The agents' gateways are somebody else's.
  - interval: 1m
    input_series:
      - {series: 'agentgateway_requests_total{namespace="agent-gateway", protocol="llm", requested_model="x", backend="y", status="500"}', values: '0+5x60'}
      - {series: 'up{namespace="ai-gateway", pod="ai-gateway-0"}', values: '0x60'}
    alert_rule_test:
      - {eval_time: 45m, alertname: AIGatewayHighErrorRate, exp_alerts: []}
      - eval_time: 45m
        alertname: AIGatewayScrapeDown
        exp_alerts: [{exp_labels: {severity: warning, component: llm-platform, namespace: ai-gateway, pod: ai-gateway-0}}]
EOF_TESTS
cd "$tmp" && promtool test rules tests.yaml
```

Run: `bash scripts/ci/tests/test-ai-gateway-telemetry.sh`
Expected: three `FAIL … still reads the Envoy stack's metrics`.

- [ ] **Step 2: port the gateway dashboard**

```bash
cat > /tmp/metrics.sed <<'S'
s/gen_ai_client_token_usage_sum\{/agentgateway_gen_ai_client_token_usage_sum{namespace=\\"ai-gateway\\", /g
s/gen_ai_server_(request_duration|time_to_first_token|time_per_output_token)_seconds_(bucket|count|sum)\{/agentgateway_gen_ai_server_\1_\2{namespace=\\"ai-gateway\\", /g
s/label_values\(gen_ai_client_token_usage_sum, gen_ai_original_model\)/label_values(agentgateway_requests_total{namespace=\\"ai-gateway\\", protocol=\\"llm\\"}, requested_model)/g
s/gen_ai_original_model/requested_model/g
S
sed -E -i -f /tmp/metrics.sed apps/base/ai/llm/grafana-dashboard-gateway.yaml
```

Then by hand in that file:

- The two panels whose query holds `error_type=~` read `gen_ai_request_model`, which is `_OTHER` for a failed call. Replace their `expr`, using `requested_model` in the first and `backend` in the second (legend `{{backend}}`):

```json
"expr": "sum by (requested_model) (rate(agentgateway_requests_total{namespace=\"ai-gateway\", protocol=\"llm\", requested_model=~\"$${model}\", status=~\"5..\", status!=\"503\"}[5m])) / sum by (requested_model) (rate(agentgateway_requests_total{namespace=\"ai-gateway\", protocol=\"llm\", requested_model=~\"$${model}\"}[5m]))"
```

- Add one panel, "Tokens per client", copied from "Token spend per model" with a free `id` and this query, legend `{{client}}`:

```json
"expr": "sum by (client) (increase(agentgateway_gen_ai_client_token_usage_sum{namespace=\"ai-gateway\"}[$__range]))"
```

- Delete the header comment (lines 1-55 describe Agent Router's exporter), the "Endpoint picker" row (plan 1 removes the feature), and "Envoy" from the description.

In `grafana-dashboard.yaml`, panel 51: `expr` becomes `sum by (status) (rate(agentgateway_requests_total{namespace=\"ai-gateway\"}[5m]))`, legend `{{status}}`, description "Requests reaching ai-gateway, by status. 503 is a stopped model being woken, 401 a bad key, 429 a client over its limit." If Proof 6 logged `0` for `status="429"` (local rate-limit 429s omitted from `agentgateway_requests_total`), drop the 429 clause from the description and note that 429s appear in access logs instead.

- [ ] **Step 3: replace the alert group.** In `vmrule-llm-slo.yaml`, from `- name: llm-gateway-slo` to the end of the file:

```yaml
    - name: llm-gateway-slo
      interval: 1m
      rules:
        # requested_model is what the client asked for (policy.yaml stores it); backend is the
        # model that answered, so a canary is another backend of the same requested_model.
        # A 503 is a model at zero being woken, so it is not an error here. A model that never
        # comes up is LLMReplicaScaleDownToZero's job.
        - record: gateway:request_rate:served_15m
          expr: |
            sum by (requested_model, backend) (
              rate(agentgateway_requests_total{namespace="ai-gateway", protocol="llm"}[15m])
            )
        - record: gateway:error_ratio:served_15m
          expr: |
            sum by (requested_model, backend) (
              rate(agentgateway_requests_total{namespace="ai-gateway", protocol="llm", status=~"5..", status!="503"}[15m])
            )
            / gateway:request_rate:served_15m
        - record: gateway:error_ratio:requested_15m
          expr: |
            sum by (requested_model) (
              rate(agentgateway_requests_total{namespace="ai-gateway", protocol="llm", status=~"5..", status!="503"}[15m])
            )
            /
            sum by (requested_model) (
              rate(agentgateway_requests_total{namespace="ai-gateway", protocol="llm"}[15m])
            )
        - alert: AIGatewayGenAITelemetryMissing
          expr: |
            absent(agentgateway_gen_ai_client_token_usage_sum{namespace="ai-gateway"})
            and on() (sum(rate(vllm:request_success_total[15m])) > 0)
          for: 15m
          labels: {severity: warning, component: llm-platform}
          annotations:
            summary: "ai-gateway telemetry is absent while vLLM is serving traffic"
            description: |
              Check the target (`up{namespace="ai-gateway"}`), then the rule that admits vmagent on
              15020 (infrastructure/base/ai-gateway/network-policy.yaml), then the series name.
              KEDA reads the same scrape: a stopped model cannot be woken while this lasts.
        - alert: AIGatewayScrapeDown
          expr: up{namespace="ai-gateway"} == 0
          for: 10m
          labels: {severity: warning, component: llm-platform}
          annotations:
            summary: "ai-gateway metrics scrape target down ({{ $labels.pod }})"
            description: |
              vmagent cannot scrape `{{ $labels.pod }}` on 15020. Its usage is not counted, and
              requests that reach it do not wake a stopped model.
        - alert: AIGatewayHighErrorRate
          expr: gateway:error_ratio:requested_15m > 0.05
          for: 10m
          labels: {severity: critical, component: llm-platform}
          annotations:
            summary: "Gateway error rate > 5% for {{ $labels.requested_model }}"
            description: |
              {{ $value | humanizePercentage }} of the requests for `{{ $labels.requested_model }}`
              failed over 15 minutes. The access log's `reason` says why.
        - alert: AIGatewayCanaryErrorRateRegression
          # A canary at 10% weight barely moves the blend: twice the blend plus 2 points is the
          # canary, not the base. 0.01 req/s is about 9 requests.
          expr: |
            (
              gateway:error_ratio:served_15m
              > on (requested_model) group_left ()
              (2 * gateway:error_ratio:requested_15m + 0.02)
            )
            and on (requested_model, backend) (gateway:request_rate:served_15m > 0.01)
          for: 15m
          labels: {severity: warning, component: llm-platform}
          annotations:
            summary: "Canary {{ $labels.backend }} erroring above its base model"
            description: |
              `{{ $labels.backend }}` fails {{ $value | humanizePercentage }} of its requests. If it
              is a canary, set its weight to 0 in the InferenceService claim.
        - alert: AIGatewayCanaryLatencyRegression
          expr: |
            (
              histogram_quantile(0.95, sum by (requested_model, gen_ai_request_model, le) (
                rate(agentgateway_gen_ai_server_time_per_output_token_bucket{namespace="ai-gateway"}[15m])))
              > on (requested_model) group_left ()
              (1.5 * histogram_quantile(0.95, sum by (requested_model, le) (
                rate(agentgateway_gen_ai_server_time_per_output_token_bucket{namespace="ai-gateway"}[15m]))))
            )
            and on (requested_model, gen_ai_request_model) (
              sum by (requested_model, gen_ai_request_model) (
                rate(agentgateway_gen_ai_server_request_duration_count{namespace="ai-gateway"}[15m])) > 0.01
            )
          for: 15m
          labels: {severity: warning, component: llm-platform}
          annotations:
            summary: "Canary {{ $labels.gen_ai_request_model }} slower than its base model"
            description: |
              p95 time per output token is {{ $value }}s, over 1.5 times the blended p95 of
              `{{ $labels.requested_model }}`.
```

`LLMReplicaScaleDownToZero` calls zero replicas abnormal. Plan 1 owns that alert's text.

- [ ] **Step 4: test and commit**

Run: `bash scripts/ci/tests/test-ai-gateway-telemetry.sh`
Expected: `SUCCESS`.

```bash
git add -A && git commit -m "feat(ai-gateway): read the gateway's own metrics in alerts and dashboards"
```

---

### Task 8: point the clients at the new gateway (release B)

**Files:**
- Modify: `apps/base/openwebui/{app,externalsecret-llm-api-key}.yaml`, `tooling/base/promptfoo/{eval-suite-configmap,externalsecret-api-key,network-policy}.yaml`, `infrastructure/base/envoy-ai-gateway/kustomization.yaml`

**Interfaces:**
- Consumes: Service `ai-gateway.ai-gateway.svc.cluster.local:8080`, OpenBao keys `ai-gateway/clients/{openwebui,promptfoo}`.

Versions, sign-up defaults, the test suite's content and the docs belong to plan 4. Only the address, the key and the network path change here.

- [ ] **Step 1: change address and key**

```bash
grep -rl 'ai-gateway.envoy-gateway-system.svc' apps tooling |
  xargs sed -i 's/ai-gateway\.envoy-gateway-system\.svc/ai-gateway.ai-gateway.svc/'
for p in apps/base/openwebui/externalsecret-llm-api-key.yaml:openwebui tooling/base/promptfoo/externalsecret-api-key.yaml:promptfoo; do
  sed -i -e 's/name: clustersecretstore/name: openbao-platform/' -e "s#key: platform-llm-api-keys#key: ai-gateway/clients/${p##*:}#" \
    -e "s/property: ${p##*:}_apikey/property: api_key/" "${p%%:*}"
done
git diff apps/base/openwebui tooling/base/promptfoo
```

Rewrite the `MoM` and `Semantic Router` comments in `apps/base/openwebui/app.yaml` (lines 3–4, 78–92, 96–99, and 223–232) and `eval-suite-configmap.yaml:10`. If a provider or test names the model `MoM`, use the model the claim serves.

Remove `httproute.yaml` from `infrastructure/base/envoy-ai-gateway/kustomization.yaml` so `ai-gateway/httproute.yaml` is the sole `HTTPRoute` claiming `llm.${private_domain_name}` during Release B, before Task 9's live test.

- [ ] **Step 2: change the network paths.** In `apps/base/openwebui/app.yaml`, the rule at line 234, and in `tooling/base/promptfoo/network-policy.yaml`, the `envoy-gateway-system` rule:

```yaml
      - toEndpoints:
          - matchLabels:
              "io.kubernetes.pod.namespace": "ai-gateway"
              "gateway.networking.k8s.io/gateway-name": "ai-gateway"
        toPorts:
          - ports:
              - { port: "8080", protocol: TCP }
```

Delete promptfoo's rule to `vllm-semantic-router`.

- [ ] **Step 3: the whole check**

Run: `grep -rnE 'MoM|envoy-gateway-system|vllm-semantic-router' apps tooling --include='*.yaml' | grep -v ai-gateway-routes; task check`
Expected: comments under `tooling/base/agent-factory` at most, then exit 0 with no `SKIP` for the suites this plan adds.

- [ ] **Step 4: run the proofs once more on the final tree**

Run: `scripts/ops/k8s/ai-gateway-proof/run.sh`
Expected: `PASS`.

- [ ] **Step 5: commit and open PR 4**

```bash
git add -A && git commit -m "feat(ai-gateway): move OpenWebUI and promptfoo to the new gateway with their own keys"
```

The body says: release A first on a running cluster; the host pin and umbrella go together (Task 9).

---

### Task 9: switch the host (`cloud-native-ref`) and prove it live

**Files:**
- Create: `clusters/{aws-0,gcp-0}/agentgateway-system.yaml`
- Modify: `clusters/{aws-0,gcp-0}/{ai-gateway,agent-platform}.yaml`, `flux/sources/ocirepo-ai-native-ref.yaml`, `scripts/ci/flux-schema/assert-cloud-shape.py`

- [ ] **Step 1: one commit with the pin and the umbrella.** Pin release B (tag and digest) in the source file, as every release does. For each cluster (`aws-0` and `gcp-0`), write `clusters/<cluster>/agentgateway-system.yaml` with `path: ./clusters/<cluster>-agentgateway-system`:

```yaml
# What ai-gateway and agent-platform share: the agentgateway controller, its CRDs and the AI
# Flux sources. Never suspend it to save money: suspend the umbrella that uses it.
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: agentgateway-system
  namespace: flux-system
spec:
  suspend: false
  prune: true
  # Removing this object must not uninstall the CRDs under every gateway.
  deletionPolicy: Orphan
  interval: 5m0s
  timeout: 5m0s
  path: ./clusters/<cluster>-agentgateway-system
  sourceRef:
    kind: OCIRepository
    name: ai-native-ref
```

In `ai-gateway.yaml` add `dependsOn: [{name: agentgateway-system}]`. In `agent-platform.yaml` replace the dependency `ai-gateway` with `agentgateway-system`. Update both header comments. Add `"clusters/gcp-0-agentgateway-system"` to `UMBRELLAS` in `scripts/ci/flux-schema/assert-cloud-shape.py` (deferred from Task 2 until Release B creates the directory).

Run: `./scripts/ci/validate-manifests.sh`
Expected: exit 0.

```bash
git add clusters flux/sources scripts/ci/flux-schema/assert-cloud-shape.py && git commit -m "feat(ai-gateway): add the shared agentgateway umbrella and pin the new gateway"
```

- [ ] **Step 2: live checklist, aws-0 first, then gcp-0.** Record each output.

```bash
# before the merge, on a running cluster
kubectl get crd agentgatewaypolicies.agentgateway.dev -o jsonpath='{.metadata.uid}{"\n"}' | tee /tmp/crd-uid
# after it
flux get kustomizations -n flux-system | grep -E '^(agentgateway|agentgateway-system|ai-sources|ai-gateway|serving-gateway|agent-gateway)[[:space:]]'
kubectl get crd agentgatewaypolicies.agentgateway.dev -o jsonpath='{.metadata.uid}{"\n"}' | diff - /tmp/crd-uid && echo "CRD kept"
kubectl -n ai-gateway get externalsecret,pushsecret,agentgatewaymodel
kubectl -n apps get externalsecret openwebui-llm-api-key
```

Expected: all Ready; `CRD kept`; every ExternalSecret and PushSecret `Synced`.

| Check | Command | Expected |
|---|---|---|
| Hosted model through the tailnet | `curl -s https://llm.<private-domain>/v1/chat/completions -H "Authorization: Bearer $KEY" -H 'content-type: application/json' -d '{"model":"tier-frontier","messages":[{"role":"user","content":"ping"}]}'` | 200 |
| No key | the same without the header | 401 |
| Revocation (SC4) | delete `clients/smana.yaml` on a branch the cluster tracks, reconcile | that key 401, OpenWebUI's 200, `bao kv get platform/ai-gateway/clients/smana` finds nothing |
| Independence (SC2) | `flux suspend kustomization agent-platform`, reconcile `ai-gateway`, resume; then the reverse | both reconcile |
| Logs (SC5) | send a unique word, search the namespace's logs for it | no result |

`KEY` is read by its owner with `bao kv get -field=api_key platform/ai-gateway/clients/smana`; never print it.

---

### Task 10: delete the Envoy stack (release C, then the host)

**Files:**
- Delete: `infrastructure/base/{envoy-gateway,envoy-gateway-ratelimit,envoy-ai-gateway,llm-gateway,vllm-semantic-router}/`, `infrastructure/{aws-0,gcp-0}/{envoy-gateway,envoy-ai-gateway,vllm-semantic-router}/`, `infrastructure/aws-0/agentgateway-poc/`, `infrastructure/aws-0/agentgateway/namespaces-poc.yaml`, `apps/base/ai/llm/ai-gateway-routes/`, `flux/sources/ocirepo-{envoy-ai-gateway,envoy-ai-gateway-crds,envoy-gateway,inferencepool,vllm-semantic-router}.yaml`
- Modify: the gate and its test, `scripts/ci/tests/test-intake-plan-wiring.py`, `scripts/ci/flux-schema/assert-agent-gateway.py`, `tooling/base/agent-factory/resources/factory.yaml`, `taskfile.yaml`, `apps/base/ai/llm/vmrule-ai-fleet.yaml` (if Plan 4 has not merged), `website/content/docs/serving/*.md` (if Plan 4 has not merged)

**Precondition:** Task 9's checklist passed on aws-0, and plan 1's composition no longer renders `envoyproxy.io` objects. Plan 4's docs and alerts updates must merge before PR 6 — or clean the 6 backticked Envoy paths in `website/content/docs/serving/*.md` and delete `LLMPlatformSemanticRouterDown` in `apps/base/ai/llm/vmrule-ai-fleet.yaml` in this PR so `verify-doc-paths.sh` passes and the critical alert does not page. Confirm that nothing else uses Envoy Gateway:

```bash
git grep -lE 'envoyproxy\.io|envoy-ai-gateway|envoy-gateway' -- '*.yaml' '*.py' '*.sh' | sort
```

Expected: only paths this task deletes or edits. Any other path: stop and find its owner.

- [ ] **Step 1: extend the gate, test first.** In `test-assert-ai-gateway.py`, before the final `print`:

```python
broken("an Envoy object left behind", "AIG9", lambda o: o.append(
    {"apiVersion": "gateway.envoyproxy.io/v1alpha1", "kind": "Backend", "metadata": {"name": "b", "namespace": "llm"}}))
```

Run it in the composite. Expected: `FAIL an Envoy object left behind -- wanted AIG9, got []`. Then in the gate, with `check_no_envoy` appended to `CHECKS` and this docstring line, `AIG9  No envoyproxy.io object is left in the bundle.`:

```python
def check_no_envoy(objs):
    return [f"AIG9: {ref(o)} is an {o['apiVersion']} object; ai-gateway runs on agentgateway"
            for o in objs if "envoyproxy.io" in str(o.get("apiVersion"))]
```

- [ ] **Step 2: delete**

```bash
git rm -r -q infrastructure/base/{envoy-gateway,envoy-gateway-ratelimit,envoy-ai-gateway,llm-gateway,vllm-semantic-router} \
  infrastructure/{aws-0,gcp-0}/{envoy-gateway,envoy-ai-gateway,vllm-semantic-router} apps/base/ai/llm/ai-gateway-routes \
  flux/sources/ocirepo-{envoy-ai-gateway,envoy-ai-gateway-crds,envoy-gateway,inferencepool,vllm-semantic-router}.yaml \
  clusters/{aws-0,gcp-0}-ai-gateway/infrastructure-{envoy-gateway,envoy-ai-gateway,vllm-semantic-router,llm-gateway}.yaml
sed -i -E '/infrastructure-(envoy-gateway|envoy-ai-gateway|vllm-semantic-router|llm-gateway)\.yaml/d' clusters/{aws-0,gcp-0}-ai-gateway/kustomization.yaml
sed -i -E '/ocirepo-(envoy-ai-gateway|envoy-ai-gateway-crds|envoy-gateway|inferencepool|vllm-semantic-router)\.yaml/d' \
  clusters/{aws-0,gcp-0}-agentgateway-system/sources/kustomization.yaml
sed -i '/ai-gateway-routes/d' apps/base/ai/llm/kustomization.yaml
# the proof of concept; the live check keeps its echo server
git mv infrastructure/aws-0/agentgateway-poc/echo-server.py scripts/ops/k8s/agentgateway-echo-server.py
sed -i 's#infrastructure/aws-0/agentgateway-poc/echo-server.py#scripts/ops/k8s/agentgateway-echo-server.py#' scripts/ops/k8s/agentgateway-poc-live-check.sh
git rm -r -q infrastructure/aws-0/agentgateway-poc infrastructure/aws-0/agentgateway/namespaces-poc.yaml \
  clusters/aws-0-agent-platform/infrastructure-agentgateway-poc.yaml
sed -i '/infrastructure-agentgateway-poc.yaml/d' clusters/aws-0-agent-platform/kustomization.yaml
cat > infrastructure/aws-0/agentgateway/kustomization.yaml <<'Y'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - ../../base/agentgateway
Y
```

`apps/gcp-0/llm/kustomization.yaml` patches or lists files from `ai-gateway-routes`: remove those entries, then `kubectl kustomize --load-restrictor=LoadRestrictionsNone apps/gcp-0/llm >/dev/null` must exit 0.

- [ ] **Step 3: follow the references**

- `assert-agent-gateway.py`: delete the `("agw-poc", "agent-router-agw")` profile, and in its test the constant `POC` and the two checks that use it (lines 32, 261-262, 270-272).
- `agentgateway-poc-live-check.sh`: make `--gateway real` the default and delete the `poc` branch. Runbook 02 uses `real` only.
- `test-intake-plan-wiring.py`: delete the block from `# --- nothing of the Envoy AI gateway's planner path is left` to the last `check(`: the files it reads are gone.
- `tooling/base/agent-factory/resources/factory.yaml` and `scripts/ci/tests/fixtures/resolved-classes-*.json`: add `ai-gateway` to line 23 (`^infrastructure/base/(...)`) and replace `agentgateway-poc` with `ai-gateway` on line 24, so a change to the human gateway keeps the same review class.
- `taskfile.yaml:80`: update the description of `agentgateway:live-check`.
- If Plan 4 has not merged yet: clean the 6 backticked Envoy paths in `website/content/docs/serving/*.md` (for `verify-doc-paths.sh`) and delete `LLMPlatformSemanticRouterDown` in `apps/base/ai/llm/vmrule-ai-fleet.yaml` (so removing `vllm-semantic-router` does not fire a critical alert).
- `clusters/*-ai-gateway/README.md`: rewrite the children, secrets and teardown tables. Teardown is `flux delete kustomization serving-gateway`; never `agentgateway`.
- `HOST-CONTRACT.md` H5: drop namespaces `llm-gateway`, `envoy-ai-gateway-system` and `envoy-gateway-system`.
- Comments that name the stack in `infrastructure/base/{agent-gateway,agent-mcp,room-broker}/`: correct each sentence, change no rule.

- [ ] **Step 4: check and commit**

Run: `task check && python3 .composite/scripts/ci/flux-schema/assert-ai-gateway.py .composite/.bundle`
Expected: exit 0, then `ai-gateway invariants: 9 checks, 0 violations` (SC3).

```bash
git add -A && git commit -m "feat(ai-gateway)!: remove Envoy Gateway, Agent Router and the Semantic Router"
```

- [ ] **Step 5: clean the host, after release C is live on every cluster.** In `cloud-native-ref`, one PR:

- Delete `crds/base/crds-envoy-gateway.yaml` and its line, and `namespaces/base/{envoy-ai-gateway-system,envoy-gateway-system,llm-gateway}.yaml` and theirs.
- Delete the two `envoyproxy.io` rules in `aggregate-rbac.yaml`, and the two Envoy namespaces from `platform-tailscale-general-gateway.yaml`.
- Delete the guarded blocks in `gen-catalog.sh`, `check_ratelimit` and the Envoy part of `check_gcp0_secrets` in `assert-cloud-shape.py`, the `envoyproxy.io` loop in `scripts/ops/aws/eks-prepare-destroy.sh:393-417`, the Envoy names in `ai-boundary.yaml`, and the deleted Envoy entries in `.gitignore`.
- The AWS Secrets Manager entry `platform-llm-api-keys` is the owner's to delete by hand.

Run: `./scripts/ci/validate-manifests.sh`
Expected: exit 0.

```bash
git add -A && git commit -m "chore(ai-gateway): remove the Envoy CRDs, namespaces and rights"
```

## Spec coverage

| Spec | Where |
|---|---|
| Independence, move without pruning, SC2 | Tasks 3, 4, 9 |
| Gateway, paths, two replicas | Task 1 |
| Keys, revocation, SC4 | Tasks 2, 5, 9 |
| Token limits, spending alert | Tasks 1, 6 |
| Seven proofs, SC1; controller at zero | Tasks 1, 8 |
| Removal, SC3 | Task 10 |
| Alerts, dashboards, prices, gate | Tasks 5, 6, 7 |
| No prompt in logs, SC5 | Tasks 1 (proof), 5 (AIG5), 9 (live) |
| Timeouts | Task 5: on the tailnet `HTTPRoute`. In-cluster clients have none, see `httproute.yaml` |
| Docs and decision records, ADR-0050 superseded | Plan 4 |
