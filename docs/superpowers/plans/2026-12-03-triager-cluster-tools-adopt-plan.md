# Cluster Tools for Triager Runs, the ai-native-ref Side: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give triager runs of the internal class the platform's read-only cluster tools (Flux and Kubernetes read, metrics, logs) by turning on Maku's opt-in second MCP server, pointed at the agents' gateway.

**Architecture:** Maku's run controller gains `runController.clusterTools` (Maku design "Cluster tools for runs", decisions C1 to C4): a matching run gets a third projected token (audience `agent-router.triager.internal`), one egress rule to the gateway's pods, and a second harness MCP entry named `cluster`. This repository sets that one value on the broker release, proves with a suite that the tools it names as read-only are a subset of what `profiles/triager.internal.yaml` grants, and rewrites runbook 06 around a triager run. The gateway needs no change: its profiles, CEL rules and ingress policy already match run pods.

**Tech Stack:** Flux `HelmRelease` of the `maku` chart, Kubernetes `NetworkPolicy` (rendered per run by Maku) beside `CiliumNetworkPolicy`, Python suites under `scripts/ci/tests/`, `helm`, `kustomize`.

**Spec:** Maku's design, section "ai-native-ref side": `docs/superpowers/specs/2026-12-03-run-cluster-tools-design.md` in the Maku repository (read-only copy at `/home/smana/Sources/maku/.worktrees/obs-cluster-tools/docs/superpowers/specs/2026-12-03-run-cluster-tools-design.md`). Companion here: [`docs/superpowers/specs/2026-12-03-agentgateway-1-8-upgrade-design.md`](../specs/2026-12-03-agentgateway-1-8-upgrade-design.md) (decision U5: the federation stays because of this).

## Local execution baseline (measured)

- The adoption branch starts at `origin/main` `8e743b996c6fee8a0b3d8a0498857dcb89f991f9`.
- D1 is not satisfied by a release: `helm show values` for Maku 0.59.0 and 0.59.1 prints no `clusterTools` block. No Maku pin moves and no tag or release is created. Offline evidence uses the chart from the adjacent local Maku implementation worktree through an integration-only render override.
- D2 is not on `origin/main`: the proxy pin is still v1.6.0. The separate local branch `feat/agentgateway-1-8-1-bump`, at `d82254c20bb015f2520397abedbfbe5600d35ca3`, contains ten bump commits and is left untouched. A separate integration worktree cherry-picks that history; the other agent's worktree and branch are never modified.
- D3 is absent from `origin/main` and is not implemented here: the owner explicitly excluded the gateway feature-adoption track. Output guardrails and MCP rate limits therefore remain integration/live prerequisites, not claims of this offline change.
- The local execution permission supersedes the plan's merge-based stop conditions and PR step. No push, pull request, merge, tag, release or cluster operation is performed. Runbook 06's new Round 8 remains unexecuted.

## Depends on

All three are verified in Task 1 before any edit; if one fails, stop.

| # | Prerequisite | How to verify |
|---|---|---|
| D1 | **A Maku release that ships `runController.clusterTools`.** Its version is not known on 2026-12-03 (newest tag: v0.59.1; the feature is designed, not built). | `helm show values oci://ghcr.io/smana/charts/maku --version <X.Y.Z> \| grep -n -A12 'clusterTools'` prints the block with `url`, `audiencePrefix`, `roles`, `classes`, `gateway`, `readOnlyTools`; and `helm template t oci://ghcr.io/smana/charts/maku --version <X.Y.Z> --set runController.enabled=true -f <values with the block> \| grep -c 'clusterTools\|CLUSTER_MCP'` is non-zero. The release notes (`gh release view v<X.Y.Z> -R Smana/maku`) name the feature. |
| D2 | **The agentgateway 1.8.1 bump is merged** (`2026-12-03-agentgateway-1-8-1-bump-plan.md`): closes the invalid-`id` authorization bypass before runs can reach the route. | `grep -n 'tag: v1.8.1' infrastructure/base/agent-gateway/parameters.yaml` prints one line on `origin/main`. |
| D3 | **The adoption PR is merged** (`2026-12-03-agentgateway-feature-adoption-plan.md`): the output mask and the per-run rate limit that Maku's design counts on (C4). | `grep -c 'name: guardrails-mcp\|name: ratelimit-mcp-internal' infrastructure/base/agent-gateway/policy-capabilities.yaml` prints `2`. The owner may waive D3 to ship the tools first; record the waiver in the PR. |

## Global Constraints

- **Worktree:** from a freshly fetched `origin/main`, after `mise trust`. Never override `HOME`.
- **Scope (C3):** triager only, internal class only, read-only tools only. No other role, no public class.
- **No gateway change:** nothing under `infrastructure/base/agent-gateway/` changes except one stale comment (Task 4). A needed gateway change means the Maku design's premise is wrong: stop and report.
- **`audiencePrefix` is `agent-router`**, never `maku-gateway` (the model gateway's; Maku's loader refuses the collision).
- **Maku tags and merges:** a Maku pin bump follows the standing merge grant; this plan creates no Maku tag.
- **Evidence:** `task check` exits 0. The live proof is the rewritten runbook 06, run in the next live session.
- **Commits:** conventional, in English, no trailers.

## File map

| File | Change |
|---|---|
| `infrastructure/base/room-broker/ocirepository.yaml:16-17`, `helmrelease.yaml:76-98,135-136`, `crd-rooms.yaml` | the Maku pin, if D1's release is newer than the pinned one |
| `infrastructure/base/room-broker/helmrelease.yaml` (inside `runController:`, after line 131) | `clusterTools` |
| `scripts/ci/tests/test-room-broker-cluster-tools.py` | new suite |
| `infrastructure/base/agent-gateway/network-policy.yaml:29-30` | comment |
| `infrastructure/base/agent-runtime/network-policy-default-deny.yaml:2-5` | comment |
| `docs/runbooks/agent-factory/06-mcp.md` | rewritten around a triager run |
| `infrastructure/base/room-broker/config.yaml` | no change (verified in Task 3) |

---

### Task 1: prerequisites, and the Maku pin

**Files:**
- Modify (only if the pinned chart lacks the value): `infrastructure/base/room-broker/ocirepository.yaml:16-17`, `infrastructure/base/room-broker/helmrelease.yaml:76-98,135-136`, `infrastructure/base/room-broker/crd-rooms.yaml`, `flux/sources/ocirepo-agent-factory.yaml`

- [ ] **Step 1: D2 and D3**

```bash
git fetch origin
git show origin/main:infrastructure/base/agent-gateway/parameters.yaml | grep -n 'tag: v1.8.1'
git show origin/main:infrastructure/base/agent-gateway/policy-capabilities.yaml | grep -c 'name: guardrails-mcp\|name: ratelimit-mcp-internal'
```

Expected: one line, then `2`.

- [ ] **Step 2: D1, on the chart this repository pins**

```bash
V=$(sed -n 's/^ *tag: "\([0-9.]*\)".*/\1/p' infrastructure/base/room-broker/ocirepository.yaml); echo "pinned: $V"
helm show values oci://ghcr.io/smana/charts/maku --version "$V" | grep -n -A12 'clusterTools'
```

Expected: the `clusterTools` block. If nothing prints, find the first release that has it (`gh release list -R Smana/maku -L 10`, then the same `helm show values` per version) and do Step 3; if no release has it, stop: the feature is not shipped.

- [ ] **Step 3 (only if Step 2 printed nothing): move the Maku pin**

The comment at `helmrelease.yaml:135` names what moves together. For the release `vX.Y.Z` found in Step 2:

```bash
crane digest ghcr.io/smana/charts/maku:X.Y.Z
for i in maku-run-controller maku-harness maku-bridge maku-opencode maku-browser maku-broker; do printf '%s ' $i; crane digest ghcr.io/smana/$i:vX.Y.Z; done
```

Write the chart tag and digest in `ocirepository.yaml:16-17`, the six image tags (`"vX.Y.Z@sha256:…"`) in `helmrelease.yaml:79,83,86,92,98,136`, the same version in `crd-rooms.yaml` and `flux/sources/ocirepo-agent-factory.yaml` (the comment at `ocirepository.yaml:3-4`: "move both tags together"), and `helmrelease.yaml:243` (`# What v0.59.0's values cannot say.`). Read the release notes for values the chart renamed. Then:

```bash
for t in scripts/ci/tests/test-room-broker-*.py; do python3 "$t" > /tmp/claude-rb.log 2>&1; echo "$(basename $t) exit=$? $(tail -1 /tmp/claude-rb.log)"; done
git add infrastructure flux && git commit -m "chore(room-broker): pin Maku vX.Y.Z"
```

Expected: every suite exit 0 (77 only without `helm`/`kustomize`, which is not evidence: install them).

---

### Task 2: the suite, written first

**Files:**
- Create: `scripts/ci/tests/test-room-broker-cluster-tools.py`

**Interfaces:**
- Consumes: `room_broker_chart.helmrelease(root, cloud)` and `room_broker_chart.render(root, cloud)` (`scripts/ci/room_broker_chart.py:44,71`), `room_broker_chart.Unavailable`; `infrastructure/base/agent-gateway/profiles/triager.internal.yaml`; `gateway.yaml` (listener `internal`, port 8081); `policies-identity.yaml` (`listener-internal` audiences); `network-policy.yaml` (`agent-router-data-plane`).
- Produces: the contract the value in Task 3 must meet.

- [ ] **Step 1: write the suite**

```python
#!/usr/bin/env python3
# requires: python3 kustomize helm
"""Cluster tools for triager runs (Maku's "cluster tools for runs" design, C1 to C4): the run controller's
runController.clusterTools on each cloud's broker release agrees with the gateway it points at.

- it names agent-router's internal listener, by its Service, port and pod labels;
- its audience prefix is the gateway's, never the model gateway's, and `agent-router.triager.internal`
  is an audience the internal listener accepts;
- the triager alone, on the internal class alone;
- every tool it classes read-only is one profiles/triager.internal.yaml grants, spelled as the gateway
  serves it (<target>_<tool>): a name outside the profile would be a read the gateway refuses, and a
  profile tool it omits stays a write in the run (denied unattended), so each omission is listed here;
- the gateway's own policy admits run pods on that port;
- the pinned chart renders the block (the run controller's config) for both clouds.

A drift would give a run a server it cannot call, or class as read-only a tool no profile grants."""
import pathlib
import sys
from urllib.parse import urlparse

try:
    import yaml
except ImportError:
    print("SKIP: pyyaml not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts/ci"))
import room_broker_chart  # noqa: E402

GW = ROOT / "infrastructure/base/agent-gateway"
CLOUDS = ("aws-0", "gcp-0")
ROLE, CLASS, PREFIX = "triager", "internal", "agent-router"
# Profile tools the run reaches another way, so the list may leave them out: RunLore's knowledge base
# comes through the broker's room tools (roomTools.knowledge, Maku EX11).
REACHED_ELSEWHERE = {"runlore-kb_kb_search", "runlore-kb_kb_get"}


def docs(path):
    return [d for d in yaml.safe_load_all(path.read_text()) if d]


profile = yaml.safe_load((GW / "profiles" / f"{ROLE}.{CLASS}.yaml").read_text())
granted = {f"{target}_{t['name'] if isinstance(t, dict) else t}" for target, tools in profile["tools"].items() for t in tools}
gateway = next(d for d in docs(GW / "gateway.yaml") if d["kind"] == "Gateway" and d["metadata"]["name"] == "agent-router")
port = next(l["port"] for l in gateway["spec"]["listeners"] if l["name"] == CLASS)
listener = next(d for d in docs(GW / "policies-identity.yaml") if d["metadata"]["name"] == f"listener-{CLASS}")
audiences = listener["spec"]["traffic"]["jwtAuthentication"]["providers"][0]["audiences"]
plane = next(d for d in docs(GW / "network-policy.yaml") if d["metadata"]["name"] == "agent-router-data-plane")
plane_labels = plane["spec"]["endpointSelector"]["matchLabels"]
admits_runs = any(
    any(e.get("matchLabels", {}).get("io.kubernetes.pod.namespace") == "agents"
        and any(x.get("key") == "agents.ogenki.io/run-id" and x.get("operator") == "Exists" for x in e.get("matchExpressions", []))
        for e in rule.get("fromEndpoints", []))
    and any(p.get("port") == str(port) for tp in rule.get("toPorts", []) for p in tp.get("ports", []))
    for rule in plane["spec"].get("ingress", []))

checks = {f"the gateway's own policy admits run pods (agents, run-id) on {port}": admits_runs}
blocks = {}
for cloud in CLOUDS:
    try:
        release = room_broker_chart.helmrelease(ROOT, cloud)
        rendered = room_broker_chart.render(ROOT, cloud)
    except room_broker_chart.Unavailable as e:
        print(f"SKIP: {e}")
        sys.exit(77)
    values = release["spec"]["values"]
    ct = (values.get("runController") or {}).get("clusterTools") or {}
    blocks[cloud] = ct
    url = urlparse(ct.get("url", ""))
    tools = ct.get("readOnlyTools") or []
    checks[f"{cloud}: clusterTools.url is agent-router's {CLASS} listener, /mcp"] = (
        url.scheme == "http" and url.hostname == f"agent-router.{gateway['metadata']['namespace']}.svc.cluster.local"
        and url.port == port and url.path == "/mcp")
    checks[f"{cloud}: the audience prefix is the gateway's, not the model gateway's"] = (
        ct.get("audiencePrefix") == PREFIX
        and ct.get("audiencePrefix") != ((values.get("broker") or {}).get("modelGateway") or {}).get("audiencePrefix"))
    checks[f"{cloud}: {PREFIX}.{ROLE}.{CLASS} is an audience the {CLASS} listener accepts"] = f"{PREFIX}.{ROLE}.{CLASS}" in audiences
    checks[f"{cloud}: the {ROLE} alone, on the {CLASS} class alone (C3)"] = ct.get("roles") == [ROLE] and ct.get("classes") == [CLASS]
    checks[f"{cloud}: egress goes to the gateway's pods, by the labels its own policy selects, on {port}"] = (
        ct.get("gateway") == {"namespace": gateway["metadata"]["namespace"], "podLabels": plane_labels, "port": port})
    checks[f"{cloud}: readOnlyTools is not empty and lists no tool twice"] = bool(tools) and len(tools) == len(set(tools))
    outside = sorted(set(tools) - granted)
    checks[f"{cloud}: every read-only tool is one profiles/{ROLE}.{CLASS}.yaml grants{': not ' + ', '.join(outside) if outside else ''}"] = not outside
    omitted = sorted(granted - set(tools) - REACHED_ELSEWHERE)
    checks[f"{cloud}: every profile tool is classed read-only or reached elsewhere{': missing ' + ', '.join(omitted) if omitted else ''}"] = not omitted
    config = next((d for d in rendered if d["kind"] == "ConfigMap" and "run-controller" in d["metadata"]["name"]
                   and any("clusterTools" in str(v) for v in (d.get("data") or {}).values())), None)
    checks[f"{cloud}: the pinned chart renders clusterTools into the run controller's config (Maku ships the feature)"] = config is not None
    policy = "\n".join(yaml.safe_dump(d) for d in rendered if d["kind"].startswith("ValidatingAdmissionPolicy"))
    checks[f"{cloud}: the run-pod admission policy names the {PREFIX} audience prefix"] = PREFIX in policy
checks["both clouds carry the same block"] = blocks[CLOUDS[0]] == blocks[CLOUDS[1]]

fails = 0
for desc, ok in checks.items():
    print(f"  {'ok  ' if ok else 'FAIL'} {desc}")
    fails += not ok
if fails:
    print(f"{fails} failure(s)")
    sys.exit(1)
print("PASS")
```

`render()` must return the documents: read `scripts/ci/room_broker_chart.py:71-95`; if it returns text, wrap it (`[d for d in yaml.safe_load_all(text) if d]`). The run controller's ConfigMap name comes from the chart template `run-controller-config.yaml`; if its `metadata.name` holds no `run-controller`, match on the template's name as rendered by D1's chart.

- [ ] **Step 2: run, red**

Run: `chmod +x scripts/ci/tests/test-room-broker-cluster-tools.py && python3 scripts/ci/tests/test-room-broker-cluster-tools.py`

Expected: `ok` for the gateway policy line, then `FAIL` for every per-cloud line except the audience one (`clusterTools` is absent), ending `… failure(s)`, exit 1.

- [ ] **Step 3: the runner picks it up**

Run: `grep -n 'test-room-broker-knowledge' scripts/ci/run-tests.sh`. If the runner lists suites by name, add `test-room-broker-cluster-tools.py` beside it; if it globs `scripts/ci/tests/test-*`, nothing to add.

- [ ] **Step 4: commit** (with Task 3, so `main` is never red): no commit yet.

---

### Task 3: the value

**Files:**
- Modify: `infrastructure/base/room-broker/helmrelease.yaml` (inside `runController:`, after the `tracing:` block that ends at line 131, before `broker:` at line 132)

- [ ] **Step 1: add the block**

The names are every tool of `infrastructure/base/agent-gateway/profiles/triager.internal.yaml` on its three cluster targets, in the profile's order, spelled `<target>_<tool>` (`prefixMode: Always`, `mcp.yaml:8-10`). The `runlore-kb` tools are left out: a triager already gets `kb_search` and `kb_get` from the broker (`roomTools.knowledge`, line 177).

```yaml
      # Cluster tools for triager runs (Maku's "cluster tools for runs" design, C1 to C4): a second MCP
      # server in the run, agent-router's internal listener, called with the run's own token of
      # audience agent-router.triager.internal. The gateway authorizes each call from
      # agent-gateway/profiles/triager.internal.yaml, masks secret-shaped output and limits the rate;
      # the run controller adds one egress rule to these pods. readOnlyTools is the bridge's second
      # lock: a tool the gateway serves and this list omits is a write in the run, denied unattended.
      # test-room-broker-cluster-tools.py holds every name to the profile. The runlore-kb tools are
      # the broker's (roomTools.knowledge below).
      clusterTools:
        url: http://agent-router.agent-gateway.svc.cluster.local:8081/mcp
        audiencePrefix: agent-router
        roles: [triager]
        classes: [internal]
        gateway:
          namespace: agent-gateway
          podLabels: {gateway.networking.k8s.io/gateway-name: agent-router}
          port: 8081
        readOnlyTools:
          - flux-operator-mcp_search_flux_docs
          - flux-operator-mcp_get_flux_instance
          - flux-operator-mcp_get_kubernetes_api_versions
          - flux-operator-mcp_get_kubernetes_resources
          - flux-operator-mcp_get_kubernetes_metrics
          - flux-operator-mcp_get_kubernetes_logs
          - mcp-victoriametrics_documentation
          - mcp-victoriametrics_query
          - mcp-victoriametrics_query_range
          - mcp-victoriametrics_metrics
          - mcp-victoriametrics_metrics_metadata
          - mcp-victoriametrics_labels
          - mcp-victoriametrics_label_values
          - mcp-victoriametrics_series
          - mcp-victoriametrics_alerts
          - mcp-victoriametrics_rules
          - mcp-victoriametrics_explain_query
          - mcp-victoriametrics_prettify_query
          - mcp-victoriametrics_metric_statistics
          - mcp-victorialogs_documentation
          - mcp-victorialogs_query
          - mcp-victorialogs_hits
          - mcp-victorialogs_facets
          - mcp-victorialogs_field_names
          - mcp-victorialogs_field_values
          - mcp-victorialogs_stats_query
          - mcp-victorialogs_stats_query_range
          - mcp-victorialogs_streams
          - mcp-victorialogs_stream_ids
          - mcp-victorialogs_stream_field_names
          - mcp-victorialogs_stream_field_values
```

Use the key names D1's `helm show values` printed: if the shipped chart spells one differently from the design (for example `gateway.labels`), follow the chart and adapt the suite's lookups in the same commit.

- [ ] **Step 2: the broker's own config needs nothing**

`config.yaml` replaces the chart's **broker** config (the postRenderer at `helmrelease.yaml:248-264`); the run controller reads its own ConfigMap, rendered from the values. Verify:

```bash
python3 - <<'PY'
import sys; sys.path.insert(0, "scripts/ci"); import room_broker_chart, yaml
for d in room_broker_chart.render(".", "aws-0"):
    if d["kind"] == "ConfigMap" and any("clusterTools" in str(v) for v in (d.get("data") or {}).values()):
        print(d["metadata"]["name"])
PY
grep -c clusterTools infrastructure/*/room-broker/config.yaml
```

Expected: one ConfigMap name that is not `room-broker-config`, then `0` for each config file. If the chart renders `clusterTools` into `room-broker-config` (the broker's), the broker reads it too: restate the block in `infrastructure/base/room-broker/config.yaml` and each cloud's copy, and add a parity check to the suite as `test-room-broker-knowledge.py:37-44` does for `roomTools.knowledge`.

- [ ] **Step 3: overlays**

```bash
grep -n -i 'runController\|clusterTools' infrastructure/aws-0/room-broker/kustomization.yaml infrastructure/gcp-0/room-broker/kustomization.yaml
```

A cloud patch that replaces `runController` wholesale would drop the block: the suite's "both clouds carry the same block" line catches it. Patch nothing unless that line fails.

- [ ] **Step 4: green**

```bash
python3 scripts/ci/tests/test-room-broker-cluster-tools.py
for t in scripts/ci/tests/test-room-broker-*.py; do python3 "$t" > /tmp/claude-rb.log 2>&1; echo "$(basename $t) exit=$?"; done
```

Expected: every line `ok`, `PASS`; every broker suite exit 0. If "the run-pod admission policy names the agent-router audience prefix" fails, read the rendered `run-pod-policy` (`helm template … | grep -n -B3 -A20 'kind: ValidatingAdmissionPolicy'`): the chart may spell the audience as a CEL regex; adapt the check to what it renders, never the chart.

- [ ] **Step 5: commit**

```bash
git add infrastructure/base/room-broker/helmrelease.yaml scripts/ci
git commit -m "feat(room-broker): give triager runs the gateway's read-only cluster tools"
```

---

### Task 4: the run-side network policy

A run's egress is closed by `agent-runtime`'s Cilium default-deny and opened by the policy Maku's run controller renders per run (`networkPolicies.mode: kubernetes`, `helmrelease.yaml:41-46`): with `clusterTools`, a matching run's `NetworkPolicy` gains one egress rule to the pods `gateway.podLabels` selects in `gateway.namespace`, on `gateway.port`. Cilium adds a `NetworkPolicy`'s allows to the `CiliumNetworkPolicy` ones. On the gateway's side, `agent-router-data-plane` already admits run pods (`network-policy.yaml:28-42`: namespace `agents`, label `agents.ogenki.io/run-id`, ports 8080 and 8081); Maku labels every run pod with that key (`internal/runctl/objects.go:17`, `LabelRunID`).

**Files:**
- Modify: `infrastructure/base/agent-gateway/network-policy.yaml:29-30` (comment)
- Modify: `infrastructure/base/agent-runtime/network-policy-default-deny.yaml:2-5` (comment)

- [ ] **Step 1: prove no manifest change is needed**

The suite's first line (`the gateway's own policy admits run pods (agents, run-id) on 8081`) is the ingress half. For the egress half, read what the chart documents and the controller renders at D1's version:

```bash
helm show values oci://ghcr.io/smana/charts/maku --version "$V" | grep -n -B2 -A14 'clusterTools'
helm template t oci://ghcr.io/smana/charts/maku --version "$V" -n agent-system -f <(python3 - <<'PY'
import sys, yaml; sys.path.insert(0, "scripts/ci"); import room_broker_chart
print(room_broker_chart.substitute(yaml.safe_dump(room_broker_chart.helmrelease(".", "aws-0")["spec"]["values"])))
PY
) | grep -n -A8 'clusterTools'
```

Expected: the run controller's config holds `gateway: {namespace: agent-gateway, podLabels: …, port: 8081}`. The per-run policy itself exists only at run time: it is checked live (runbook 06, step 2 below). Confirm the labels select the proxy pods the controller generates: `parameters.yaml:52-63` uses the same `gateway.networking.k8s.io/gateway-name: agent-router` label in its topology constraints.

DNS: a run already resolves cluster names for the broker and the model gateway (the chart's per-run policy allows kube-dns); `agent-router.agent-gateway.svc.cluster.local` needs nothing more.

- [ ] **Step 2: the two comments**

`infrastructure/base/agent-gateway/network-policy.yaml:29-30`:

```yaml
    # Run pods only (and the probe sandbox): since Maku's cluster tools, a triager run of the internal
    # class calls :8081/mcp; its own NetworkPolicy, from the run controller, opens the egress. A run of
    # any other role holds no such rule and no token of these audiences.
```

`infrastructure/base/agent-runtime/network-policy-default-deny.yaml:2-5`, append one sentence to the comment: `# A triager run of the internal class also gets one rule to agent-router's pods on 8081 (runController.clusterTools).`

- [ ] **Step 3: verify and commit**

```bash
kubectl kustomize infrastructure/base/agent-runtime >/dev/null && python3 -c 'import yaml,sys; list(yaml.safe_load_all(open("infrastructure/base/agent-gateway/network-policy.yaml")))' && echo ok
git add infrastructure/base/agent-gateway/network-policy.yaml infrastructure/base/agent-runtime/network-policy-default-deny.yaml
git commit -m "docs(agent-gateway): the run-side policy that reaches the MCP route is the run controller's"
```

---

### Task 5: runbook 06, around a triager run

**Files:**
- Modify: `docs/runbooks/agent-factory/06-mcp.md` (lines 1-143 rewritten; `## Results` and below kept; the "Live checklist" sections of the two agentgateway PRs kept, their probe commands left as the fallback path)

- [ ] **Step 1: rewrite the head and the steps**

Replace lines 1-143 with the text below. It follows `docs/docs-style.md` for a reader who was not there: what the path is, then what to run, then what to expect.

````markdown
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

The probe sandbox (`scripts/ops/k8s/agent-probe.yaml`) still reaches the same route with an
implementer's token: steps 5 and 6 use it for the denials a real run never attempts.

## Prerequisites

- Runbook 00 done. See [README.md](README.md).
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
RUN=$(task agent:run -- --role triager --class internal --task "List the Flux Kustomizations that are not Ready, then query VictoriaLogs for one error line from the flux-system namespace in the last hour. Report both in the room. Change nothing." | tail -1)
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
OTHER=$(task agent:run -- --role implementer --class internal --task "Run 'sleep 300' in the terminal, then finish. Change nothing." | tail -1)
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
kubectl apply -f "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe.yaml
kubectl wait -n agents sandbox/agent-probe --for=condition=Ready --timeout=10m
kubectl cp "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe-mcp.sh agents/agent-probe:/tmp/mcp.sh -c probe
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh public tools/list | grep -o '"name":"[^"]*"'
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal tools/list | grep -o '"name":"[^"]*"'
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal tools/call '{"name":"flux-operator-mcp_get_kubernetes_logs","arguments":{"name":"octo-sts","namespace":"agent-system"}}'
kubectl logs -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router --since=2m | grep 'authorization denied for tool'
kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_resources","arguments":{"apiVersion":"v1","kind":"Secret"}}'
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

Expected: `no`, `yes`, `no`, `no`, `no`, `no`. `--subresource=log` asks the real question
(`pods/log` would check a pod named `log`). Secrets fail everywhere, for every role.

### Cleanup

```bash
kubectl delete -f "$AI_NATIVE_REF_DIR"/scripts/ops/k8s/agent-probe.yaml
kubectl delete agentrun -n agents $RUN --ignore-not-found
```
````

The former Step 0 (the Envoy AI Gateway session seed) is dropped from this runbook: it guards a controller that serves no agent MCP traffic. Before deleting it, check that controller still runs (`grep -rn 'envoy-ai-gateway' clusters/ flux/ | head -3`); if it does, move the step unchanged to `docs/runbooks/agent-factory/04-gateway-secrets-budgets.md` under a heading "MCP session seed (Envoy AI Gateway)" instead of deleting it.

- [ ] **Step 2: a new empty results round**

Above `### Round 7 — gcp-0, 2026-09-30`, and replace the blockquote at line 147 (`> Every round below predates phase H …`) by:

```markdown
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
```

- [ ] **Step 3: check the flags and paths the runbook names**

```bash
grep -n -A12 'agent:run:' taskfile.yaml | head -20; grep -n -- '--role\|--class\|--task' scripts/ops/k8s/agent-run.sh | head
./scripts/ci/validate-links.sh 2>&1 | tail -2; ./scripts/ci/verify-doc-paths.sh 2>&1 | tail -2
grep -rn '06-mcp.md#' docs website/content | head
```

Expected: `agent-run.sh` takes `--role`, `--class`, `--task` and accepts `triager` (if it refuses the role, the runbook's Step 2 uses the path that creates triager runs today, a RunLore investigate task: [runbook 20](20-runlore-agent-to-agent.md); write that command instead). No broken link, no missing path; every anchor other pages link into (`06-mcp.md#…`) still exists or the linking page is updated in this commit.

- [ ] **Step 4: commit**

```bash
git add docs
git commit -m "docs(runbooks): rewrite runbook 06 around a triager run's cluster tools"
```

---

### Task 6: `task check`, and the pull request

- [ ] **Step 1: evidence**

```bash
git fetch origin && git rebase origin/main
task check 2>&1 | tee /tmp/claude-task-check-cluster-tools.log | tail -40
grep -n 'test-room-broker-cluster-tools' /tmp/claude-task-check-cluster-tools.log
```

Expected: exit 0; the suite's line shows `PASS`, not `SKIP`. Then `pre-commit run --from-ref origin/main --to-ref HEAD`: all hooks pass.

- [ ] **Step 2: open the PR** titled `feat(room-broker): cluster tools for triager runs`, in English, with:
  - D1's evidence (the Maku version, the `helm show values` lines), D2, D3 (or the owner's waiver);
  - the suite's output;
  - "The gateway is unchanged: profiles, CEL rules and ingress policy already match run pods";
  - "Live proof: runbook 06, Round 8, next live session. After it: revisit the 60/min, burst 20 rate limit against the triager's measured rate (agentgateway design, A4)";
  - the tail of `task check`.

## Self-review against the Maku design's "ai-native-ref side"

| Item | Task |
|---|---|
| Set `runController.clusterTools` on the broker release, tool names from `profiles/triager.internal.yaml` | 3 |
| The gateway needs no change (profiles, CEL rules, ingress policy) | 2 (suite line), 4 (verified; comments only) |
| The run-side network policy | 4 (Maku renders it per run; default-deny unchanged; checked live in runbook 06 step 2) |
| `readOnlyTools` ⊆ the triager profile's grants | 2 |
| Runbook 06 rewritten around a triager run | 5 |
| Depends on the 1.8.1 bump; guardrails and rate limit from the adoption PR | "Depends on" D2, D3 |
| The Maku release that ships the feature, verified | "Depends on" D1, Task 1 |
