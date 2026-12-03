# 06 — MCP tools

Proves that agentgateway's MCP federation (one `AgentgatewayBackend`, `agent-mcp`, behind a route
and an `Allow` list per listener, `public` and `internal`, in `infrastructure/base/agent-gateway/mcp.yaml`)
exposes exactly the tools each role/class
combination should see — `public` carries no cluster-read tool for any role (documentation plus the
role's `room_*` tools), `internal` adds real cluster-read tools but keeps logs off-limits to the
implementer role — and that the backing
`flux-operator-mcp` ServiceAccount's own Kubernetes RBAC excludes secrets, independent of what the
gateway's `Allow` lists permit. See [README.md](README.md) for prerequisites; run
[00](README.md#runbook-00-one-time-cluster-setup) first.

> **Since R3 (#376), this runbook describes the pre-R3 path.** Runs created by Maku's run-controller call the room tools on `room-broker:8090` directly, authenticated by TokenReview (`roomTools.auth: tokenreview` in `infrastructure/base/room-broker/helmrelease.yaml`), and do not reach agentgateway's MCP federation, `flux-operator-mcp` or the VictoriaMetrics/VictoriaLogs MCPs.

## Prerequisites

- Runbook 00 done. No owner action.

## Steps

### Step 0 — the MCP session seed is the generated one

This guards the Envoy AI Gateway controller, which no longer serves any agent MCP traffic since phase H
(#2429); agentgateway federates with `sessionRouting: Stateless`. Keep it while that controller runs
`ai-gateway`.

```bash
kubectl get pods -n envoy-ai-gateway-system -l app.kubernetes.io/instance=envoy-ai-gateway,app.kubernetes.io/name=ai-gateway-helm -o json \
  | jq -r '[.items[].spec.containers[].args[]? | select(startswith("--mcpSessionEncryptionSeed="))
           | sub("^--mcpSessionEncryptionSeed="; "")
           | if . == "default-insecure-seed" then "INSECURE" elif length == 48 then "generated" else "length \(length)" end]
           | unique | join(",")'
```

Expected: `generated`, never the value itself. `INSECURE` means the HelmRelease's `valuesFrom`
(`ai-gateway-mcp-session-seed`, key `seed`) no longer reaches the chart: stop, every MCP session ID
is encrypted with a published seed. `length N` means the value is not the 48-character `Password`
generator's. An empty output means the flag moved: read the pod's args by hand.

### Step 1 — the routes are accepted

```bash
flux get kustomizations -n flux-system | grep -E '^(agent-mcp|agent-gateway)[[:space:]]'
kubectl get httproute -n agent-system agentgateway-mcp-public agentgateway-mcp-internal \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.parents[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'
```

Expected: both Kustomizations `Ready=True`; both routes `True`. If one is not, read its condition message before
continuing.

### Step 2 — SC-08 (no API route from a run), quick recheck

```bash
RUN=$(task agent:run -- --role implementer --class public --task "Run 'sleep 300' in the terminal, then finish. Change nothing." | tail -1)
kubectl wait -n agents agentrun/$RUN --for=jsonpath='{.status.phase}'=Running --timeout=15m
kubectl exec -n agents $RUN -c harness -- ls /var/run/secrets/kubernetes.io ; echo "exit=$?"
kubectl delete agentrun -n agents $RUN --wait
```

Expected: `No such file or directory`, `exit=2` (already proven in runbook 01; kept here since it
gates whether the rest of this runbook's tool checks mean anything).

### Step 3 — SC-17 (MCP half): `public` has no cluster-read tool

```bash
kubectl apply -f "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe.yaml
kubectl wait -n agents sandbox/agent-probe --for=condition=Ready --timeout=10m
kubectl cp "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe-mcp.sh agents/agent-probe:/tmp/mcp.sh -c probe
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh public tools/list | grep -o '"name":"[^"]*"'
```

Expected: exactly the three documentation tools `flux-operator-mcp_search_flux_docs`,
`mcp-victoriametrics_documentation` and `mcp-victorialogs_documentation`. No `get_kubernetes_*`, no
`query`, no other tool. agentgateway names every tool `<target>_<tool>` (`prefixMode: Always`), the
target being the server's name in `agent-mcp`.

No `room-broker_*` tool for the probe: the broker answers only a live run's `sub` (403 otherwise), and
`failureMode: FailOpen` drops a refusing target from the list. A real implementer run also sees
`room-broker_room_read`, `room-broker_room_post`, `room-broker_room_progress` and
`room-broker_room_handoff`. `scripts/ops/k8s/agentgateway-poc-checks.py` asserts the same set (L3).

### Step 4 — `internal` adds real read tools, gated by role

```bash
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal tools/list | grep -o '"name":"[^"]*"'
```

Expected (the probe is an `implementer`):

| Backend | Implementer sees | Never |
|---|---|---|
| `flux-operator-mcp` | `search_flux_docs`, `get_flux_instance`, `get_kubernetes_api_versions`, `get_kubernetes_metrics` | `get_kubernetes_logs`, `get_kubernetes_resources` |
| `mcp-victoriametrics` | 13 tools | `tsdb_status`, `active_queries`, `top_queries` |
| `mcp-victorialogs` | `documentation` only | the query tools |
| `room-broker` | `room_read`, `room_post`, `room_progress`, `room_handoff` (a live run only, as in Step 3) | `room_verdict` |

Other roles, from their profiles in `infrastructure/base/agent-gateway/profiles/` (rendered into `mcp.yaml`'s Allow lists): reviewer, tester and triager also
get `get_kubernetes_resources`, `get_kubernetes_logs` and the VictoriaLogs query tools. Room tools:
reviewer `room_read`, `room_post`, `room_progress`, `room_verdict`; tester all five; triager `room_read`, `room_post`, `room_progress`,
`room_handoff`.

### Step 5 — SC-12: an implementer is denied the logs tool by the gateway, and the backend SA has no secrets access

```bash
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal tools/call '{"name":"flux-operator-mcp_get_kubernetes_logs","arguments":{"name":"octo-sts","namespace":"agent-system"}}'
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_logs","arguments":{"name":"octo-sts","namespace":"agent-system"}}'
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
kubectl delete -f "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe.yaml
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
| U6 | `/v1/models` | `kubectl exec -n agents agent-probe -c probe -- sh -c 'curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $(cat /var/run/secrets/probe/internal/token)" http://agent-router.agent-gateway.svc.cluster.local:8081/v1/models'` | `404` |
| U7 | The 2026-07-28 revision | `kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal server/discover` | `HTTP 200` and a `result` |
| U8 | The liveness probe is the post-renderer's | `kubectl get deploy -n agentgateway-system agentgateway -o jsonpath='{.spec.template.spec.containers[0].livenessProbe.httpGet.path}'` | `/readyz` |
| U9 | A budget outage admits the call | runbook 04's store-outage step | the wait before admission, recorded (`policy-budgets.yaml` says 10 s on 1.6) |

### Adoption (written 2026-12-03, not yet run)

| # | Check | Command | Expected |
|---|---|---|---|
| A1 | The model rule reads `llm.requestModel` | a reviewer-class call with a model outside its profile (runbook 04's refusal step) | `403`, and the access log line names `jwt.sub` |
| A2a | A Secret read is a tool error | `sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_resources","arguments":{"apiVersion":"v1","kind":"Secret"}}'` | `HTTP 200`, `"isError":true`, the message names `kind`; no call in `flux-operator-mcp`'s log |
| A2b | Tool output is masked | `sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"mcp-victorialogs_query","arguments":{"query":"token=","limit":5}}'` | no `token=<value>` in the answer; `[MASKED:pair]` where one was |
| A2c | The guardrail and the Allow list both apply | `kubectl get agentgatewaypolicy -n agent-system guardrails-mcp agentgateway-mcp-internal -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.ancestors[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'`, then Step 5's denied call | both `True`; the denied call still answers `-32602` (two policies set `backend.mcp` on different targets: the offline tests cannot see the controller's merge) |
| A3 | A target is contacted only for its roles | `sh /tmp/mcp.sh internal tools/list`, then `kubectl logs -n runlore deploy/runlore --since=1m \| grep -c mcp` | no `runlore-kb_` tool for the implementer probe; `0` requests at RunLore |
| A4 | The per-run limit | 85 `tools/call` in a loop from the probe (`for i in $(seq 85); do sh /tmp/mcp.sh internal tools/call '{"name":"flux-operator-mcp_search_flux_docs","arguments":{"query":"x"}}' \| grep -c '"isError":true'; done \| sort \| uniq -c`) | tool errors appear after the bucket empties (two replicas: up to twice the bucket); `tools/list` still answers |
| A4b | The LLM budget still applies | runbook 04's per-run budget check | an LLM call is still budgeted; the MCP limit counts requests, not LLM tokens |
| A6 | A triager's real `tools/call` rate | `sum by (ar_agent) (rate(agentgateway_mcp_requests_total[5m]))` on a triager run, once Maku's cluster tools ship | recorded; the 60/min, burst 20 value is revisited against it |

A5 (new MCP server versions) and the F29 ping re-measurement are deferred: the offline adoption did not have
those images, release notes or digests. The three server pins and both `MCP_HEARTBEAT_INTERVAL: "0"`
switches are unchanged in this adoption.

Until Maku's cluster tools ship, the probe is the only caller of this path (see the note at the top).

## Results

> Every round below predates phase H (#2429): it ran against Envoy's MCPRoutes, whose tool names
> read `<server>__<tool>` and whose denial was `access denied`, HTTP 403.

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
| 3 — `public` tools | Exactly 3 docs tools | `flux-operator-mcp__search_flux_docs`, `mcp-victoriametrics__documentation`, `mcp-victorialogs__documentation` — exactly 3, no `get_kubernetes_*`, no `query` | PASS |
| 4 — `internal` tools | Implementer: no logs tool; full VM set; VL docs only | 5 flux tools (`search_flux_docs`, `get_flux_instance`, `get_kubernetes_api_versions`, `get_kubernetes_resources`, `get_kubernetes_metrics`, no `get_kubernetes_logs`); all 13 `mcp-victoriametrics` tools; only `mcp-victorialogs__documentation` | PASS |
| 5 — SC-12 denial | Refused | `flux-operator-mcp__get_kubernetes_logs` call → `access denied`, HTTP 403 (the bare, unprefixed name instead fails with a generic 400 before authz runs — see correction above) | PASS |
| 5 — RBAC | `no` (secrets), `yes` (pods/log) | `can-i get secrets --as=...flux-operator-mcp -A` → `no`; `can-i get pods/log` → `yes` | PASS | <!-- pragma: allowlist secret -->

See also: [the factory from your coding agent](19-factory-from-your-agent.md).
RunLore files tasks through the same API: see [runbook 20](20-runlore-agent-to-agent.md).
