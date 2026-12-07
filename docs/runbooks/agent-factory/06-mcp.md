# 06 — MCP tools

A triager run of the internal class has two MCP servers. `platform` is the broker's room tools on
`room-broker:8090`. `cluster` is agentgateway's federation of the platform's read-only servers
(`agent-mcp`, behind the `internal` listener of `agent-router`), which the run calls with its own
token of audience `agent-router.triager.internal`. Every other run has `platform` only.

```mermaid
flowchart LR
  subgraph run["Triager run (internal)"]
    H["Harness"]
  end
  H -- "platform" --> B["room-broker :8090"]
  H -- "cluster" --> G["agent-router :8081 /mcp"]
  G --> F["flux-operator-mcp"]
  G --> VM["mcp-victoriametrics"]
  G --> VL["mcp-victorialogs"]
```

This runbook proves four things:

1. a triager run reads cluster state, a metric and a log line through the gateway, under its own trace;
2. the gateway grants it exactly `infrastructure/base/agent-gateway/profiles/triager.internal.yaml`,
   refuses a Secret read as a tool error and masks secret-shaped output;
3. a run of another role has no `cluster` server and no way to the route;
4. `flux-operator-mcp`'s own RBAC excludes secrets, whatever the gateway allows.

The local probe in Step 5 uses short-lived ServiceAccount tokens and loopback port-forwards. Maku's
run-pod admission accepts only run-controller pods, so it refuses the legacy `agent-probe` Sandbox.
Steps 5 and 6 use the local caller for the denials a real run never attempts.

## Prerequisites

- Runbook 00 done. See [README.md](README.md).
- An existing room for the repository you pass to `task agent:run`. Set `ROOM` to its ID and pass
  `--room "$ROOM"` to both runs below. This runbook requires the room for the `platform` server and
  Step 3's report; a roomless run cannot satisfy that check.
- The broker release sets `runController.clusterTools`
  (`kubectl get helmrelease -n agent-system room-broker -o jsonpath='{.spec.values.runController.clusterTools.url}'`
  prints `http://agent-router.agent-gateway.svc.cluster.local:8081/mcp`).
- agentgateway runs v1.8.1 (the "Live checklist" below, U1).

## Steps

### Step 1 — the routes are accepted

```bash
flux get kustomizations -n flux-system | grep -E '^(agent-mcp|agent-gateway)[[:space:]]'
kubectl get httproute -n agent-system agentgateway-mcp-public agentgateway-mcp-internal \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.parents[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'
```

Expected: both Kustomizations `Ready=True`; both routes `True`.

### Step 2 — a triager run gets the `cluster` server, its token and its egress rule

```bash
RUN=$(task agent:run -- --role triager --class internal --room "$ROOM" --task "List the Flux Kustomizations that are not Ready, then query VictoriaLogs for one error line from the flux-system namespace in the last hour. Call mcp-victorialogs_query with its required start argument set to an RFC3339 timestamp one hour before the call. Report both in the room. Change nothing." | tail -1)
kubectl wait -n agents agentrun/$RUN --for=jsonpath='{.status.phase}'=Running --timeout=15m
kubectl get pod -n agents $RUN -o json | jq -r '.spec.volumes[].projected.sources[]?.serviceAccountToken | select(.) | .audience'
kubectl get pod -n agents $RUN -o json | jq -r '.spec.containers[].env[]? | select(.name|startswith("CLUSTER_MCP")) | "\(.name)=\(.value)"'
kubectl get networkpolicy -n agents -o json | jq -r --arg r "$RUN" '.items[] | select(.metadata.name|contains($r)) | .spec.egress[] | select(any(.ports[]?; .port==8081)) | .to'
```

Expected: three audiences, one of them `agent-router.triager.internal`; `CLUSTER_MCP_URL` (the URL
above) and `CLUSTER_MCP_TOKEN_FILE`; one egress peer selecting namespace `agent-gateway` and pods
labelled `gateway.networking.k8s.io/gateway-name: agent-router`.

### Step 3 — the run reads through the gateway, under its trace

```bash
kubectl wait -n agents agentrun/$RUN --for=jsonpath='{.status.phase}'=Succeeded --timeout=30m
kubectl logs -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router --since=40m \
  | grep "$RUN" | grep -o 'mcp[^ ]*tool[^ ]*=[^ ]*' | sort | uniq -c
```

Expected: at least one `flux-operator-mcp` tool (`get_kubernetes_resources` or `get_flux_instance`)
and one `mcp-victorialogs` tool, each `http.status=200`; the room holds the run's report. In the
run page's trace, the gateway's `tools/call` spans sit under the run's span (the harness sends
`traceparent` to `cluster` as to `platform`).

### Step 4 — another role has no `cluster` server and no route

```bash
OTHER=$(task agent:run -- --role implementer --class internal --room "$ROOM" --task "Run 'sleep 300' in the terminal, then finish. Change nothing." | tail -1)
kubectl wait -n agents agentrun/$OTHER --for=jsonpath='{.status.phase}'=Running --timeout=15m
kubectl get pod -n agents $OTHER -o json | jq -r '[.spec.containers[].env[]? | select(.name|startswith("CLUSTER_MCP"))] | length'
kubectl get pod -n agents $OTHER -o json | jq -r '.spec.volumes[].projected.sources[]?.serviceAccountToken | select(.) | .audience'
kubectl exec -n agents $OTHER -c harness -- sh -c 'curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://agent-router.agent-gateway.svc.cluster.local:8081/mcp; echo "exit=$?"'
kubectl exec -n agents $OTHER -c harness -- ls /var/run/secrets/kubernetes.io ; echo "exit=$?"
kubectl delete agentrun -n agents $OTHER --wait
```

Expected: `0`; no `agent-router.*` audience; the curl times out (`000`, `exit=28`): the run's policy
holds no rule to the gateway; `No such file or directory` (SC-08: no API token in a run).

### Step 5 — what the gateway grants and refuses

```bash
PROBE=agent-mcp-probe-$(date +%s)
TMP=$(mktemp -d)
PF=
cleanup_probe() {
  trap - EXIT INT TERM HUP
  [ -z "$PF" ] || kill "$PF" 2>/dev/null || true
  kubectl delete serviceaccount -n agents "$PROBE" --ignore-not-found --wait=true --timeout=60s
  rm -rf "$TMP"
}
trap cleanup_probe EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
chmod 700 "$TMP"
mkdir -p "$TMP/secrets/public" "$TMP/secrets/internal" "$TMP/secrets/internal-reviewer"
kubectl create serviceaccount -n agents "$PROBE"
kubectl create token -n agents "$PROBE" --audience=agent-router.implementer.public --duration=30m >"$TMP/secrets/public/token"
kubectl create token -n agents "$PROBE" --audience=agent-router.implementer.internal --duration=30m >"$TMP/secrets/internal/token"
kubectl create token -n agents "$PROBE" --audience=agent-router.reviewer.internal --duration=30m >"$TMP/secrets/internal-reviewer/token"
{ printf 'Authorization: Bearer '; cat "$TMP/secrets/internal/token"; } >"$TMP/internal.auth"
sed -e "s|/var/run/secrets/probe|$TMP/secrets|" -e 's/PORT=8080/PORT=18080/' -e 's/PORT=8081/PORT=18081/' \
  "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe-mcp.sh >"$TMP/mcp.sh"
kubectl port-forward --address 127.0.0.1 -n agent-gateway svc/agent-router 18080:8080 18081:8081 >"$TMP/port-forward.log" 2>&1 &
PF=$!
ready=000
for _ in $(seq 1 20); do
  ready=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/mcp || true)
  [ "$ready" != 000 ] && break
  sleep 1
done
[ "$ready" != 000 ] || { echo "agent-router port-forward did not start" >&2; exit 1; }
mcp() { AGENT_ROUTER_HOST=127.0.0.1 sh "$TMP/mcp.sh" "$@"; }
mcp public tools/list | grep -o '"name":"[^"]*"'
mcp internal tools/list | grep -o '"name":"[^"]*"'
mcp internal tools/call '{"name":"flux-operator-mcp_get_kubernetes_logs","arguments":{"name":"octo-sts","namespace":"agent-system"}}'
kubectl logs -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router --since=2m | grep 'authorization denied for tool'
mcp internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_resources","arguments":{"apiVersion":"v1","kind":"Secret"}}'
```

Expected:

| Call | Answer |
|---|---|
| `public` list | exactly `flux-operator-mcp_search_flux_docs`, `mcp-victoriametrics_documentation`, `mcp-victorialogs_documentation` (SC-17: no cluster-read tool on `public`) |
| `internal` list (the probe is an implementer) | 4 Flux tools without `get_kubernetes_resources` and `get_kubernetes_logs`, 13 VictoriaMetrics tools without `tsdb_status`, `active_queries`, `top_queries`, VictoriaLogs' `documentation` only, no `runlore-kb_` tool |
| the implementer's logs call | JSON-RPC `-32602`, `unknown resource`; one proxy log line `mcp: authorization denied for tool` naming it (SC-12) |
| the reviewer's Secret read | `HTTP 200`, `"isError":true`, a message naming `kind`; nothing in `flux-operator-mcp`'s log |

Tools are named `<target>_<tool>` (`prefixMode: Always`). Other roles' sets are their profiles in
`infrastructure/base/agent-gateway/profiles/`.

### Step 6 — the backend's own floor

```bash
kubectl auth can-i get secrets --as=system:serviceaccount:agent-system:flux-operator-mcp -A
kubectl auth can-i get pods --subresource=log --as=system:serviceaccount:agent-system:flux-operator-mcp -n flux-system
kubectl auth can-i get pods --subresource=log --as=system:serviceaccount:agent-system:flux-operator-mcp -n security
kubectl auth can-i get configmaps --as=system:serviceaccount:agent-system:flux-operator-mcp -n security
kubectl auth can-i list nodes --as=system:serviceaccount:agent-system:flux-operator-mcp
kubectl auth can-i get secrets --as=system:serviceaccount:agent-system:flux-operator-mcp -n flux-system
```

A denied call answers like a missing tool: JSON-RPC error `-32602`, `unknown resource`, never a
permission error (ADR-0053). The proof that it was a denial is the proxy's log, since agentgateway 1.7
(#3710): `mcp: authorization denied for tool: <name>`. The second call is the control: the reviewer's
`Allow` list grants the same name, so its call must reach the server. `kubectl auth can-i get
pods/log` would check a pod *named* `log`; `--subresource=log` asks the real question.

Expected: the implementer's call answers `-32602`, and
`kubectl logs -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router --since=2m | grep 'authorization denied for tool'`
prints one line naming `get_kubernetes_logs`. No `matchExpressions` entry in `agentgateway-mcp-internal`
grants `implementer` this tool. The reviewer's call is not `-32602`: it reaches `flux-operator-mcp`,
whose RBAC then refuses `pods/log` in `agent-system` (the floor below); `no`;
`yes` for `pods/log` in `flux-system`, `no` for `pods/log` in `security`, `no` for `configmaps` in
`security`, `no` for `list nodes` (cluster-scoped, no namespace), `no` for `secrets` in `flux-system`
too (the `flux-system` Role grants only `configmaps` and `pods/log`, in that namespace alone; the
cluster-wide `agent-mcp-flux-read` ClusterRole grants neither `pods/log` nor `configmaps` any more,
and never granted `secrets`).

**What this proves:** SC-12 — an implementer calling `get_kubernetes_logs` is denied at the gateway
layer, and the backend's own RBAC is a second, independent, namespace-scoped floor: `pods/log` and
`configmaps` are readable only in `flux-system`, nowhere else, and `secrets` fails everywhere for
every role.

**What Step 3–4 together prove:** SC-17 (MCP half) — cluster-read tools (metrics, resources, logs)
are `internal`-only; `public` sees documentation and room tools regardless of role.

### Cleanup

```bash
cleanup_probe
kubectl delete agentrun -n agents $RUN --ignore-not-found
```

## Live checklist: agentgateway 1.8.1 (written 2026-12-03, not yet run)

Run on the next live cluster, after the release that carries the v1.8.1 pins reconciles. Offline, the
wire tests already hold each line against the real proxy (`scripts/ci/tests/test-agent-capabilities-wire.sh`).

| # | Check | Command | Expected |
|---|---|---|---|
| U1 | The controller and agent-router proxy replicas run v1.8.1 | `kubectl get pods -n agentgateway-system -o jsonpath='{..image}'`; `kubectl get pods -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router -o jsonpath='{range .items[*]}{.metadata.name}{" "}{..image}{"\n"}{end}'` | the two digests of `helmrelease.yaml` and `parameters.yaml`. A proxy still on v1.6.0: touch the Gateway (`kubectl annotate gateway -n agent-gateway agent-router bump=$(date +%s) --overwrite`) |
| U2 | The CRD release fits | `flux get helmrelease -n agentgateway-system agentgateway-crds` | `Ready=True` (v1.8.0 failed here: 1 MiB Secret) |
| U3 | Every policy is accepted | `kubectl get agentgatewaypolicy -A -o json \| jq -r '.items[] \| select(any(.status.ancestors[]?.conditions[]?; .type=="Accepted" and .status!="True")) \| .metadata.name'` | no line |
| U4 | A denied tool | Step 5's first call | `-32602`, and one `authorization denied for tool` log line |
| U5 | A denied tool with an invalid `id` | Step 5's first call with `"id":"7 "`, then `null`, then `{"n":7}` (edit the probe's JSON-RPC payload) | refused each time; no `get_kubernetes_logs` line in `kubectl logs -n agent-system deploy/flux-operator-mcp --since=2m` |
| U6 | `/v1/models` | `curl -s -o /dev/null -w "%{http_code}" -H @"$TMP/internal.auth" http://127.0.0.1:18081/v1/models` | `404` |
| U7 | The 2026-07-28 revision | `mcp internal server/discover` | `HTTP 200` and a `result` |
| U8 | The liveness probe is the post-renderer's | `kubectl get deploy -n agentgateway-system agentgateway -o jsonpath='{.spec.template.spec.containers[0].livenessProbe.httpGet.path}'` | `/readyz` |
| U9 | A budget outage admits the call | runbook 04, Part D Step 5 | `200` before, during and after the store outage; the wait before admission, recorded (`policy-budgets.yaml` says 10 s on 1.6) |

The local probe remains the denial-test caller; triager runs use the same route through `clusterTools`.

### Adoption (written 2026-12-03, not yet run)

| # | Check | Command | Expected |
|---|---|---|---|
| A1 | The model rule reads `llm.requestModel` | a reviewer-class call with a model outside its profile (runbook 04's refusal step) | `403`, and the access log line names `jwt.sub` |
| A2a | A Secret read is a tool error | `mcp internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_resources","arguments":{"apiVersion":"v1","kind":"Secret"}}'` | `HTTP 200`, `"isError":true`, the message names `kind`; no call in `flux-operator-mcp`'s log |
| A2b | Tool output is masked | `START=$(date -u -d '1 hour ago' +%FT%TZ); mcp internal-reviewer tools/call "$(jq -nc --arg start "$START" '{name:"mcp-victorialogs_query",arguments:{query:"token=",start:$start,limit:5}}')"` | no `token=<value>` in the answer; `[MASKED:pair]` where one was |
| A2c | The guardrail and the Allow list both apply | `kubectl get agentgatewaypolicy -n agent-system guardrails-mcp agentgateway-mcp-internal -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.ancestors[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'`, then Step 5's denied call | both `True`; the denied call still answers `-32602` (two policies set `backend.mcp` on different targets: the offline tests cannot see the controller's merge) |
| A3 | A target is contacted only for its roles | `mcp internal tools/list`, then `kubectl logs -n runlore deploy/runlore --since=1m \| grep -c mcp` | no `runlore-kb_` tool for the implementer probe; `0` requests at RunLore |
| A4 | The per-run limit | 85 `tools/call` in a loop from the probe (`for i in $(seq 85); do mcp internal tools/call '{"name":"flux-operator-mcp_search_flux_docs","arguments":{"query":"fl"}}' \| grep -c '"isError":true'; done \| sort \| uniq -c`) | tool errors appear after the bucket empties (two replicas: up to twice the bucket); `tools/list` still answers |
| A4b | The LLM budget still applies | runbook 04's per-run budget check | an LLM call is still budgeted; the MCP limit counts requests, not LLM tokens |
| A5 | MCP server versions | `kubectl get pods -n agent-system -o jsonpath='{range .items[*]}{..image}{"\n"}{end}' \| grep mcp` | flux-operator-mcp v0.64.0, mcp-victoriametrics v1.22.0 and mcp-victorialogs v1.11.0 at their pinned digests; `mcp-victoriametrics` memory under its limit after 10 min (`kubectl top pod`) |
| A6 | A triager's real `tools/call` rate | `sum by (ar_agent) (rate(agentgateway_mcp_requests_total[5m]))` on a triager run, once Maku's cluster tools ship | recorded; the 60/min, burst 20 value is revisited against it |

For A4, keep `fl` or another query of at least two characters: flux-operator-mcp rejects a
one-character query, so those validation errors do not prove the rate limit.

F29 was re-measured offline on 2026-12-06 with `MCP_HEARTBEAT_INTERVAL` absent: each new VictoriaMetrics
server sent two `ping` requests in 75 seconds on its initialized GET stream. Both switches therefore stay `0`.

## Results

> The rounds below Round 8 predate phase H (#2429) and Maku's cluster tools: they ran the probe
> against Envoy's MCPRoutes, whose tool names read `<server>__<tool>` and whose denial was
> `access denied`, HTTP 403. Their step numbers are the old runbook's.

### Round 8 — not yet run (triager path, agentgateway 1.8.1)

| Step | Expected | Observed | Pass/Fail |
|---|---|---|---|
| 1 — routes accepted | `Ready=True`, both `True` | | |
| 2 — token, env, egress rule | audience `agent-router.triager.internal`; `CLUSTER_MCP_*`; one peer to `agent-router` on 8081 | | |
| 3 — reads under the run's trace | a Flux tool and a VictoriaLogs tool, 200; spans under the run | | |
| 4 — another role | no `cluster` server, no audience, no route | | |
| 5 — grants and refusals | the four rows above | | |
| 6 — RBAC floor | `no`, `yes`, `no`, `no`, `no`, `no` | | |

### Round 7 — gcp-0, 2026-09-30 (`integration/agent-factory` @ `a2c645ba`)

| Step | Expected | Observed | Pass/Fail |
|---|---|---|---|
| 0 — MCP session seed | generated | `generated` | PASS |
| 1 — routes accepted | `Ready=True`, both `True` | `agent-mcp` `Ready=True`; `agent-mcp-internal` `True`, `agent-mcp-public` `True` | PASS |
| 2 — SC-08 recheck | No `kubernetes.io` dir | Run `xplane-run-6qnowwxl` (shared with runbooks 01, 03 and 05): `No such file or directory`, exit=2 | PASS |
| 3 — `public` tools | Exactly 3 docs tools | `flux-operator-mcp__search_flux_docs`, `mcp-victorialogs__documentation`, `mcp-victoriametrics__documentation` | PASS |
| 4 — `internal` tools | Implementer: 4 Flux tools, no logs/resources; 13 VM tools; VL docs only | Flux: `search_flux_docs`, `get_flux_instance`, `get_kubernetes_api_versions`, `get_kubernetes_metrics`. 13 `mcp-victoriametrics` tools, none of `tsdb_status`, `active_queries` or `top_queries`. Only `mcp-victorialogs__documentation` | PASS |
| 5 — SC-12 denial | Refused | `flux-operator-mcp__get_kubernetes_logs` → `access denied`, `HTTP 403` | PASS |
| 5 — RBAC | `no`, `yes`, `no`, `no`, `no`, `no` | `get secrets -A` `no`; `configmaps -n security` `no`; `list nodes` `no`; `get secrets -n flux-system` `no`. **The two `pods/log` lines as written answer the wrong question.** `kubectl auth can-i get pods/log` parses `log` as a pod *name*, so it answered `yes` in `security` through the cluster-wide `get pods`. With `--subresource=log`, the answers are `no` in `security` and `yes` in `flux-system`. A SubjectAccessReview agrees: `allowed:false` in `security`, `allowed:true` in `flux-system` "by RoleBinding agent-mcp-flux-read/flux-system". Use `kubectl auth can-i get pods --subresource=log …` | PASS (with the corrected command) | <!-- pragma: allowlist secret -->

### Earlier rounds — aws-0

| Step | Expected | Observed | Pass/Fail |
|---|---|---|---|
| 0 — MCP session seed | generated | | |
| 1 — routes accepted | `Ready=True`, both `True` | `agent-mcp` `SUSPENDED=False READY=True`; both `agent-mcp-internal` and `agent-mcp-public` MCPRoutes `Accepted=True` | PASS |
| 2 — SC-08 recheck | No `kubernetes.io` dir | Run `xplane-run-n6uymuev`: `ls: cannot access '/var/run/secrets/kubernetes.io': No such file or directory`, exit=2 | PASS |
| 3 — `public` tools | Exactly 3 docs tools | `flux-operator-mcp__search_flux_docs`, `mcp-victorialogs__documentation`, `mcp-victoriametrics__documentation` — exactly 3, no `get_kubernetes_*`, no `query` | PASS |
| 4 — `internal` tools | Implementer: no logs tool; full VM set; VL docs only | 5 flux tools (`search_flux_docs`, `get_flux_instance`, `get_kubernetes_api_versions`, `get_kubernetes_resources`, `get_kubernetes_metrics`, no `get_kubernetes_logs`); all 13 `mcp-victoriametrics` tools; only `mcp-victorialogs__documentation` | PASS |
| 5 — SC-12 denial | Refused | `flux-operator-mcp__get_kubernetes_logs` call → `access denied`, HTTP 403 (the bare, unprefixed name instead fails with a generic 400 before authz runs — see correction above) | PASS |
| 5 — RBAC | `no` (secrets), `yes` (pods/log) | `can-i get secrets --as=...flux-operator-mcp -A` → `no`; `can-i get pods/log` → `yes` | PASS | <!-- pragma: allowlist secret -->

See also: [the factory from your coding agent](19-factory-from-your-agent.md).
RunLore files tasks through the same API: see [runbook 20](20-runlore-agent-to-agent.md).
