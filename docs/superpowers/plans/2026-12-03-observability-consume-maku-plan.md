# Consume Maku's Dashboards and Alerts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete this repository's copies of the product dashboards and alert rules and load the `agent-factory` chart's instead, keeping only what is this platform's own: four alerts and the node-pool panel.

**Architecture:** The umbrella release this repository already installs (`HelmRelease/agent-factory`, `agent-system`) renders the chart's dashboards as ConfigMaps and its alerts as a `PrometheusRule` and a `VMRule`. Each inline `GrafanaDashboard` becomes a thin object that points at one ConfigMap, with the same uid. The gateway's scrape stops renaming agentgateway's metrics, so every reader moves to the upstream names, and each scrape labels its series with the `job` the chart's rules select.

**Tech Stack:** Flux (`HelmRelease`, kustomize), grafana-operator (`GrafanaDashboard`, `GrafanaFolder`), VictoriaMetrics operator (`VMRule`, `VMPodScrape`, `VMServiceScrape`; it converts `PrometheusRule` objects), Cilium network policies, Python and bash tests under `scripts/ci/tests/`, `promtool`.

**Spec:** Maku's `docs/superpowers/specs/2026-12-03-observability-convergence-design.md`, section "ai-native-ref consumes" (decisions O1, O4, O5, fixed). Read it in the Maku repository at the tag named below.

## Depends on

| Dependency | Why | How to verify before starting |
|---|---|---|
| A Maku chart release that carries step 1 of the observability convergence (Maku plan `docs/superpowers/plans/2026-12-03-observability-step1-merge-and-correct-plan.md`). It is the first `agent-factory` chart version after `0.59.x` whose `values.yaml` has `monitoring.alsoCover`. Call it `<V>` below and write the real number in the pull request | The values, the merged dashboards, the moved alerts and the recording rules exist only from that version | `helm show values oci://ghcr.io/smana/charts/agent-factory --version <V> \| grep -n 'alsoCover\|collectorJob\|rateLimit:'` prints the three keys; `helm pull oci://ghcr.io/smana/charts/agent-factory --version <V> --untar -d "$(mktemp -d)"` then `ls <dir>/agent-factory/files/rules` lists `recording.yaml`, `budgets.yaml`, `traces.yaml` |
| The same release of the `maku-gateway` chart | Tracing on the model gateway (`tracing.backendRef`) | `helm show values oci://ghcr.io/smana/charts/maku-gateway --version <V> \| grep -n '^tracing:'` |
| The host's `PrometheusRule` conversion | The chart's alerts are a `PrometheusRule`; this platform evaluates `VMRule`s | `grep -rn "prometheus\|PrometheusRule" .host/observability/base/victoria-metrics-k8s-stack 2>/dev/null \| head`, after `task host-profile`: the VictoriaMetrics operator must convert Prometheus objects (its default) and the `monitoring.coreos.com` CRDs must be installed. If either is missing, that is a cloud-native-ref pull request first, then a `HOST_REF` bump here |
| The agentgateway 1.8.1 bump (`docs/superpowers/plans/2026-12-03-agentgateway-1-8-1-bump-plan.md`) | Only for the MCP error alert, which reads a label 1.8 adds | Not blocking: on 1.6 that alert is silent |

Do not start before the first two rows hold: every task below pins or reads `<V>`.

## Global Constraints

- Work in a git worktree branched from `origin/main`; rebase onto a freshly fetched `origin/main` before every push.
- `task check` is the evidence. Never claim done without its output.
- Every child keeps `sourceRef: {kind: OCIRepository, name: ai-native-ref}`; no host file is vendored; a host change is a cloud-native-ref pull request first.
- The host's platform constitution applies to every object added: default-deny `CiliumNetworkPolicy`, least privilege, no hardcoded credentials.
- Dashboard uids do not change: `agents-overview`, `agent-factory`, `agent-room`, `agent-run`, `agent-identity`, `agent-fleet`, `agent-gateway`.
- Kept here, and only these: the alerts `AgentGvisorPoolNearLimit`, `RoomLogDiskFilling`, `PolicyBotUnavailable`, `AnthropicFleetNearCap`; the node-pool panel; the vLLM and Envoy AI Gateway dashboards and rules (`apps/base/ai/llm/`, `infrastructure/base/llm-gateway/`), which this plan does not touch except for one namespace filter.
- Site pages follow `docs/docs-style.md`; runbooks are not site pages but must pass the link check.
- Commits are conventional, in English, with no trailers. Never run a command with `HOME=...` or `env -i`.

---

## Verified before planning (read in the code)

| Question | Answer |
|---|---|
| What installs the chart | `tooling/base/agent-factory/helmrelease.yaml`: `HelmRelease/agent-factory` in `agent-system`, values from `ConfigMap/agent-factory-helm-values` (`helm-values-configmap.yaml`). It enables `maku-factory` only: the broker is `HelmRelease/room-broker` (the `maku` chart, `infrastructure/base/room-broker/`), the model gateway `HelmRelease/model-gateway` (the `maku-gateway` chart, namespace `agent-gateway`, `infrastructure/base/agent-gateway/model-gateway/`). The umbrella chart's source is `flux/sources/ocirepo-agent-factory.yaml`. |
| The copies | `observability/base/agent-platform/`: seven `GrafanaDashboard` objects with inline JSON (`grafana-dashboard-*.yaml`, namespace `observability`, `folderRef: agents`), four `VMRule` files (`vmrule.yaml`, `vmrule-logs.yaml`, `vmrule-rooms.yaml`, `vmrule-agent-factory.yaml`), `grafana-folder.yaml`, the trace collector and its `ReferenceGrant`. |
| The relabelling | `infrastructure/base/agent-gateway/vmpodscrape.yaml`: two `VMPodScrape`s (`agent-router`, `model-gateway`), each renaming `agentgateway_gen_ai_client_token_usage_*` to `gen_ai_client_token_usage_*`, the duration histogram to `gen_ai_server_request_duration_seconds_*`, token types `input_cache_read` and `input_cache_write` to `cached_input` and `cache_creation_input`, and `gen_ai_system` to `gen_ai_provider_name`. |
| Who reads the relabelled names | `tooling/base/agent-factory/helm-values-configmap.yaml` (`meter.query`); `observability/base/agent-platform/vmrule.yaml` (`AnthropicFleetNearCap`, the token-spend and cache rules); the seven dashboards; `scripts/ops/github/cohort-row.py`; `scripts/ci/tests/` (`test-agent-cache-alerts.sh`, `test-agent-cost-rules.sh`, `test-agent-dashboard-*.{py,sh}`, `test-agent-identity-*.{py,sh}`, `test-agent-observability.py`, `test-cohort-row.py`, `flux-schema/test-assert-agent-gateway.py`); runbooks 04, 07, 08, 14. The Envoy AI Gateway emits `gen_ai_client_token_usage_*` natively, in `envoy-gateway-system`: `infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml` (`FrontierSpendGuardTripped`), `apps/base/ai/llm/`, and `scripts/ops/cost-crosscheck.py:163` read that one and are not agentgateway's. |
| The `job` label the chart selects | The chart's rules select `up{job="room-broker"}`, `job="run-controller"`, `job="egress-proxy"`, and every gateway series by `job="<gateway name>"`. Here: `VMServiceScrape/room-broker` and `/agent-factory` set no `jobLabel`; the two gateway `VMPodScrape`s set none; the run controller and the egress proxy have no scrape object in this repository. |
| The trace collector's policy | `observability/base/agent-platform/agent-traces-collector.yaml:270-302`: ingress on 4317 from `agent-router`'s pods and the factory, on 4318 from run pods. The model gateway is not admitted. `referencegrant-agent-traces.yaml` already allows any `AgentgatewayPolicy` of `agent-gateway` to name the collector's Service. |
| The rate limiter | `infrastructure/base/agent-gateway/ratelimit.yaml`: domain `agent-router`, pods `agent-ratelimit-*`, namespace `agent-gateway`. |
| The broker's network mode | `infrastructure/base/room-broker/helmrelease.yaml:45-46`: `networkPolicies.mode: kubernetes`. The chart renders its egress-proxy rules only when the umbrella's `maku.networkPolicies.mode` says so too. |

## Decisions made while planning

1. **The `GrafanaDashboard` objects move to `agent-system`.** A `configMapRef` reads a ConfigMap of the object's own namespace, and the chart renders its ConfigMaps in the release namespace. `allowCrossNamespaceImport: true` (already set) lets the Grafana instance of `observability` import them. The `GrafanaFolder` `agents` moves with them, because `folderRef` names a folder object beside the dashboard.
2. **Scrapes take the chart's `job` contract.** One relabel per scrape object sets `job` to the component's name, instead of loosening the chart's selectors.
3. **`AnthropicFleetNearCap` reads the gateway's priced counter.** It used a token-times-price join over the relabelled names; `agentgateway_gen_ai_client_cost_usd_total` is the same figure, priced by the same catalog, with no join.
4. **`MakuEgressInstallClosedRefusal` becomes the chart's metric rule.** It was a LogsQL rule here because the egress proxy was not scraped; this plan scrapes it.
5. **The price records stay.** `llm-gateway-prices` (generated by `scripts/ci/gen-prices.py`) keeps its Envoy-era token type names: after this plan only `scripts/ops/cost-crosscheck.py` and the Envoy AI Gateway's pages read them, and those series are Envoy's.

## File Structure

| File | Change | Responsibility |
|---|---|---|
| `flux/sources/ocirepo-agent-factory.yaml`, `tooling/base/agent-factory/crds/ocirepository.yaml`, `infrastructure/base/agent-gateway/model-gateway/ocirepository.yaml`, image pins in the three values files | Modify | the chart release `<V>` |
| `tooling/base/agent-factory/helm-values-configmap.yaml` | Modify | `monitoring.*`, `maku.networkPolicies.mode`, `meter.query` |
| `infrastructure/base/agent-gateway/vmpodscrape.yaml` | Modify | no relabelling; `job` |
| `infrastructure/base/room-broker/vmpodscrape-run-path.yaml` | Create | scrapes of the run controller and the egress proxy |
| `infrastructure/base/room-broker/vmservicescrape.yaml`, `tooling/base/agent-factory/vmservicescrape.yaml`, `observability/base/agent-platform/agent-traces-collector.yaml` | Modify | `job`; the model gateway admitted |
| `infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml` | Modify | `tracing` |
| `observability/base/agent-platform/grafana-dashboard-*.yaml` (seven) | Rewrite | thin `configMapRef` objects |
| `observability/base/agent-platform/grafana-dashboard-agents-nodepool.yaml` | Create | the node-pool panel |
| `observability/base/agent-platform/vmrule-platform.yaml` | Create | the four kept alerts |
| `observability/base/agent-platform/vmrule.yaml`, `vmrule-logs.yaml`, `vmrule-rooms.yaml`, `vmrule-agent-factory.yaml` | Delete | — |
| `observability/base/agent-platform/kustomization.yaml`, `grafana-folder.yaml` | Modify | the resource list; the folder's namespace |
| `infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml` | Modify | a namespace filter |
| `scripts/ci/tests/test-agent-dashboards-deployed.py` | Create | the chart's dashboards are deployed |
| `scripts/ci/tests/*` (table in Task 8) | Delete or shrink | — |
| `scripts/ops/github/cohort-row.py`, `scripts/ci/tests/test-cohort-row.py`, `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py` | Modify | upstream names |
| `docs/runbooks/agent-factory/04-gateway-secrets-budgets.md`, `07-end-to-end.md`, `08-observability.md` | Modify | upstream names; where the dashboards come from |

---

## Task 1: pin the chart release and write the deployment test

**Files:**
- Modify: `flux/sources/ocirepo-agent-factory.yaml`, `tooling/base/agent-factory/crds/ocirepository.yaml`, `infrastructure/base/agent-gateway/model-gateway/ocirepository.yaml`, and the Maku image tags and digests in `tooling/base/agent-factory/helm-values-configmap.yaml`, `infrastructure/base/room-broker/helmrelease.yaml` and `infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml`
- Create: `scripts/ci/tests/test-agent-dashboards-deployed.py`

**Interfaces:**
- Consumes: the release `<V>` (see "Depends on").
- Produces: the test `test-agent-dashboards-deployed.py`, which later tasks make pass; the constant list `UIDS` in it.

- [ ] **Step 1: Verify the dependency.** Run the two `helm show values` commands of "Depends on". Stop if either prints nothing.

- [ ] **Step 2: Write the failing test.** Create `scripts/ci/tests/test-agent-dashboards-deployed.py`:

```python
#!/usr/bin/env python3
# requires: python3
"""The product dashboards and alerts come from the agent-factory chart (Maku's observability
convergence, decisions O1 and O5), not from copies in this repository:

- the umbrella release turns the chart's dashboards and rules on, for the components the other two
  releases install, with this platform's gateway namespace and datasources;
- each product dashboard is a GrafanaDashboard that points at the chart's ConfigMap of the same uid,
  in the release's namespace, and carries no inline JSON;
- this repository's own rules are the four platform alerts and nothing else;
- no scrape renames agentgateway's metrics, and each scrape sets the job label the chart selects."""
import pathlib
import sys

try:
    import yaml
except ImportError:
    print("SKIP: pyyaml not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
DIR = ROOT / "observability/base/agent-platform"
UIDS = ["agents-overview", "agent-factory", "agent-room", "agent-run", "agent-identity", "agent-fleet", "agent-gateway"]
KEPT = {"AgentGvisorPoolNearLimit", "RoomLogDiskFilling", "PolicyBotUnavailable", "AnthropicFleetNearCap"}
errors = []


def docs(rel):
    return [d for d in yaml.safe_load_all((ROOT / rel).read_text()) if d]


def check(ok, message):
    if not ok:
        errors.append(message)


values = yaml.safe_load(next(d for d in docs("tooling/base/agent-factory/helm-values-configmap.yaml")
                             if d.get("kind") == "ConfigMap")["data"]["values.yaml"])
mon = values.get("monitoring", {})
check(mon.get("dashboards", {}).get("enabled") is True, "monitoring.dashboards.enabled is true on the umbrella release")
check(mon.get("prometheusRule", {}).get("enabled") is True, "monitoring.prometheusRule.enabled is true on the umbrella release")
check(sorted(mon.get("alsoCover", [])) == ["gateway", "rooms", "run-path", "slack"], "monitoring.alsoCover covers the broker, the run path, the gateway and Slack, which other releases install")
check(mon.get("gateway") == {"name": "model-gateway", "namespace": "agent-gateway"}, "monitoring.gateway names agent-gateway/model-gateway")
check(mon.get("dashboards", {}).get("logs", {}).get("type") == "victorialogs", "monitoring.dashboards.logs.type is victorialogs")
check(mon.get("dashboards", {}).get("traces", {}).get("uid") == "VictoriaTraces", "monitoring.dashboards.traces.uid is VictoriaTraces")
check(mon.get("traces", {}).get("collectorJob") == "agent-traces-collector", "monitoring.traces.collectorJob is agent-traces-collector")
check(mon.get("rateLimit") == {"domain": "agent-router", "podPrefix": "agent-ratelimit"}, "monitoring.rateLimit names the agent router's limiter")
check(values.get("maku", {}).get("networkPolicies", {}).get("mode") == "kubernetes", "maku.networkPolicies.mode matches the broker release, so the egress proxy's rules render")
check(values.get("maku", {}).get("runs", {}).get("namespace", "agents") == "agents", "the dashboards' runs namespace is agents")

seen = {}
for path in sorted(DIR.glob("grafana-dashboard-*.yaml")):
    for d in docs(path.relative_to(ROOT)):
        if d.get("kind") == "GrafanaDashboard":
            seen[d["metadata"]["name"]] = d
for uid in UIDS:
    d = seen.get(uid)
    if d is None:
        errors.append(f"no GrafanaDashboard {uid}")
        continue
    spec = d["spec"]
    check("json" not in spec, f"{uid}: no inline JSON")
    check(spec.get("configMapRef") == {"name": f"maku-dashboard-{uid}", "key": f"{uid}.json"}, f"{uid}: configMapRef names maku-dashboard-{uid}")
    check(d["metadata"].get("namespace") == "agent-system", f"{uid}: in agent-system, beside the chart's ConfigMap")
    check(spec.get("allowCrossNamespaceImport") is True, f"{uid}: the Grafana of observability may import it")
    check(spec.get("folderRef") == "agents", f"{uid}: in the agents folder")
extra = set(seen) - set(UIDS) - {"agents-nodepool"}
check(not extra, f"dashboards this repository still owns: {sorted(extra)}")
check("json" in seen.get("agents-nodepool", {}).get("spec", {}), "agents-nodepool: the node-pool panel stays here, inline")

alerts = set()
for path in sorted(DIR.glob("vmrule*.yaml")):
    for d in docs(path.relative_to(ROOT)):
        for g in d.get("spec", {}).get("groups", []):
            alerts |= {r["alert"] for r in g["rules"] if "alert" in r}
check(alerts == KEPT, f"this repository's agent alerts are {sorted(KEPT)}, got {sorted(alerts)}")

scrapes = (ROOT / "infrastructure/base/agent-gateway/vmpodscrape.yaml").read_text()
check("metricRelabelConfigs" not in scrapes, "the gateway scrapes rename no metric")
for d in docs("infrastructure/base/agent-gateway/vmpodscrape.yaml"):
    name = d["metadata"]["name"]
    relabels = [r for e in d["spec"]["podMetricsEndpoints"] for r in e.get("relabelConfigs", [])]
    check({"targetLabel": "job", "replacement": name} in relabels, f"VMPodScrape {name}: job={name}, as the chart's rules select it")

if errors:
    print("\n".join("FAIL: " + e for e in errors))
    sys.exit(1)
print("agent dashboards and alerts come from the chart")
```

- [ ] **Step 3: Run it and see it fail.**

```bash
python3 scripts/ci/tests/test-agent-dashboards-deployed.py
```

Expected: a `FAIL:` line for every check above, exit 1.

- [ ] **Step 4: Pin the release.** In each of the three `OCIRepository` files, set `ref.tag` to `"<V>"` with its comment (`# maku v<V>`) and the chart's digest (`helm show chart oci://… --version <V>` prints nothing about digests; use `crane digest ghcr.io/smana/charts/<chart>:<V>` or `flux pull artifact`'s output, as the file's own comment describes). Move the six Maku image tags and digests the same way, as the previous bump did:

```bash
git log --oneline -5 -- flux/sources/ocirepo-agent-factory.yaml
git show --stat "$(git log -1 --format=%H -- flux/sources/ocirepo-agent-factory.yaml)"
```

Expected: the last bump's commit lists every file a Maku release touches here. Change the same lines, nothing else.

- [ ] **Step 5: Commit.**

```bash
git add flux tooling infrastructure scripts/ci/tests/test-agent-dashboards-deployed.py
git commit -m "chore(agent-factory): pin the Maku release that carries the merged dashboards and alerts"
```

`task check` fails at this commit on the new test, by design: it passes at Task 8. Do not push before then.

---

## Task 2: turn the chart's dashboards and rules on

**Files:**
- Modify: `tooling/base/agent-factory/helm-values-configmap.yaml` (under `values.yaml`, top level; and `maku:` at `:15-17`)

**Interfaces:**
- Consumes: the chart's values `monitoring.alsoCover`, `monitoring.gateway`, `monitoring.dashboards`, `monitoring.prometheusRule`, `monitoring.traces.collectorJob`, `monitoring.rateLimit`.
- Produces: in `agent-system`, ConfigMaps `maku-dashboard-<uid>` (label `grafana_dashboard: "1"`), `PrometheusRule/maku`, `VMRule/maku-logs`.

- [ ] **Step 1: Add the values.** In `tooling/base/agent-factory/helm-values-configmap.yaml`, extend the `maku:` block (`:15-17`) and add a `monitoring:` block at the same level as `maku-factory:`:

```yaml
    maku:
      agentRunPolicies:
        creators: [system:serviceaccount:agent-system:agent-factory]
      # Read by the chart's monitoring only (maku.enabled stays false: the broker is its own
      # release, infrastructure/base/room-broker): its mode, so the egress proxy's rules render.
      networkPolicies:
        mode: kubernetes
    # The product dashboards and alerts come from the chart (Maku's observability convergence): one
    # ConfigMap per dashboard, one PrometheusRule, one VMRule for the rule that reads logs. This
    # repository keeps four platform alerts and the node-pool panel (observability/base/agent-platform).
    monitoring:
      # The broker, its run controller and Slack App, and the model gateway are other releases here.
      alsoCover: [rooms, run-path, gateway, slack]
      gateway:
        name: model-gateway
        namespace: agent-gateway
      traces:
        collectorJob: agent-traces-collector
      rateLimit:
        domain: agent-router
        podPrefix: agent-ratelimit
      prometheusRule:
        enabled: true
        # kube-state-metrics exports the AgentRun and Repository condition series here.
        kubeStateMetrics: true
        docsURL: https://maku.build/docs
      dashboards:
        enabled: true
        logs:
          type: victorialogs
        traces:
          uid: VictoriaTraces
```

Check three facts before keeping these lines: `grep -n "slack" tooling/base/agent-factory/slack-app/*.yaml | head -3` (the Slack App is a separate release: keep `slack` in `alsoCover`; if the directory is not deployed on every cluster, the Slack alerts must be listed in `monitoring.prometheusRule.disabled` in that cluster's overlay); `grep -rn "customResourceState\|agentrun_" .host/observability 2>/dev/null | head -3` after `task host-profile` (kube-state-metrics exports `agentrun_*`: if not, set `kubeStateMetrics: false`); and that `https://maku.build/docs/operations/failures/` exists, since every alert's `runbook_url` is built on `docsURL` (the link check fetches what the repository links to, not the chart's annotations: open one by hand).

- [ ] **Step 2: Render what the release will apply.**

```bash
dir="$(mktemp -d)" && helm pull oci://ghcr.io/smana/charts/agent-factory --version <V> --untar -d "$dir"
yq '.data."values.yaml"' tooling/base/agent-factory/helm-values-configmap.yaml >"$dir/values.yaml"
helm template agent-factory "$dir/agent-factory" -n agent-system -f "$dir/values.yaml" >"$dir/out.yaml"
yq ea -r 'select(.kind == "ConfigMap" and (.metadata.name | test("^maku-dashboard-"))) | .metadata.name' "$dir/out.yaml"
yq ea -r 'select(.kind == "PrometheusRule") | .spec.groups[].name' "$dir/out.yaml"
yq ea -r 'select(.kind == "VMRule") | .spec.groups[].rules[].alert' "$dir/out.yaml"
grep -c 'namespace=\\"agent-gateway\\"' "$dir/out.yaml"
```

Expected: eight ConfigMaps (the seven uids and `maku-dashboard-upkeep-routines`); groups `maku-recording`, `maku-rooms`, `maku-factory`, `maku-run-path`, `maku-slack`, `maku-gateway`, `maku-budgets`, `maku-traces`; the alert `AgentCacheMarkerMissing`; a count above zero. If the template fails on the seam gate (the chart checks an enabled component's secrets), the message names the value: this repository's values file already satisfies it for `maku-factory`, and `alsoCover` enables no component.

- [ ] **Step 3: Check the `PrometheusRule` reaches the alerting stack.**

```bash
grep -rn "prometheusrule\|disable_prometheus_converter\|enabledPrometheusConverter" .host/observability 2>/dev/null | head
```

Expected: nothing that disables the VictoriaMetrics operator's conversion of `PrometheusRule` objects, and the `PrometheusRule` CRD among the host's CRDs. If conversion is off or the CRD is absent, stop: open the cloud-native-ref pull request named in "Depends on".

- [ ] **Step 4: Run the test.** `python3 scripts/ci/tests/test-agent-dashboards-deployed.py` — Expected: the ten value checks no longer fail; the dashboard, alert and scrape checks still do.

- [ ] **Step 5: Commit.** `git add tooling && git commit -m "feat(agent-factory): load the chart's dashboards and alerts on the umbrella release"`

---

## Task 3: scrapes on the chart's contract, with no relabelling

**Files:**
- Modify: `infrastructure/base/agent-gateway/vmpodscrape.yaml` (whole file)
- Modify: `infrastructure/base/room-broker/vmservicescrape.yaml`, `tooling/base/agent-factory/vmservicescrape.yaml`
- Create: `infrastructure/base/room-broker/vmpodscrape-run-path.yaml`; add it to `infrastructure/base/room-broker/kustomization.yaml`
- Modify: `tooling/base/agent-factory/helm-values-configmap.yaml:162` (`meter.query`, and the comment at `:154-155`)
- Modify: the network policies that admit the scraper to the run controller and the egress proxy

**Interfaces:**
- Consumes: the chart's selectors (`job="room-broker"`, `"agent-factory"`, `"run-controller"`, `"egress-proxy"`, `"model-gateway"`, and any gateway of the namespace by its own name).
- Produces: series under agentgateway's own names; `job` labels as the chart's rules select them.

- [ ] **Step 1: List the contract from the chart.**

```bash
grep -oh 'job="[a-z-]*"' "$dir"/agent-factory/files/rules/*.yaml | sort | uniq -c
```

Expected: `job="room-broker"`, `job="run-controller"`, `job="egress-proxy"` and (as `__GATEWAY_NAME__` before the render) the gateway's. Any other job this prints needs a scrape with that label too: add it to this task.

- [ ] **Step 2: Rewrite the gateway scrapes.** Replace `infrastructure/base/agent-gateway/vmpodscrape.yaml` with:

```yaml
# The agent router's and the model gateway's proxies, under agentgateway's own metric names: the
# chart's dashboards, alerts and the run meter read them as upstream emits them (Maku's
# observability convergence, decision O4), so no series is renamed here. An upstream rename is
# caught by the chart's AgentRouterMetricContractBroken.
#
# job is each Gateway's name: the chart's rules and dashboards select a gateway by it, and the
# gateway page splits its panels by it. Without the relabel the operator would set
# job=<namespace>/<scrape name>.
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMPodScrape
metadata:
  name: agent-router
  namespace: agent-gateway
spec:
  selector:
    matchLabels:
      gateway.networking.k8s.io/gateway-name: agent-router
  namespaceSelector:
    matchNames:
      - agent-gateway
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      interval: 30s
      relabelConfigs:
        - targetLabel: job
          replacement: agent-router
---
# The model gateway (maku-gateway, agent-gateway/model-gateway), which the runs call.
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMPodScrape
metadata:
  name: model-gateway
  namespace: agent-gateway
spec:
  selector:
    matchLabels:
      gateway.networking.k8s.io/gateway-name: model-gateway
  namespaceSelector:
    matchNames:
      - agent-gateway
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      interval: 30s
      relabelConfigs:
        - targetLabel: job
          replacement: model-gateway
```

- [ ] **Step 3: Set `job` on the two service scrapes.** In `infrastructure/base/room-broker/vmservicescrape.yaml` and `tooling/base/agent-factory/vmservicescrape.yaml`, add under the endpoint (`interval: 30s`):

```yaml
      relabelConfigs:
        - targetLabel: job
          replacement: room-broker        # agent-factory in the other file
```

- [ ] **Step 4: Scrape the run controller and the egress proxy.** Create `infrastructure/base/room-broker/vmpodscrape-run-path.yaml`:

```yaml
# The run controller and the egress proxy, which the room-broker release installs (the maku chart).
# The chart's run-path alerts read them: RunControllerDown, RunControllerPreflightFailing,
# EgressProxyDown and MakuEgressInstallClosedRefusal, which replaces this platform's log rule of
# the same name. job is the component's name, as those rules select it.
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMPodScrape
metadata:
  name: run-controller
  namespace: agent-system
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: run-controller
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      interval: 30s
      relabelConfigs:
        - targetLabel: job
          replacement: run-controller
---
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMPodScrape
metadata:
  name: egress-proxy
  namespace: agent-system
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: egress-proxy
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      interval: 30s
      relabelConfigs:
        - targetLabel: job
          replacement: egress-proxy
```

List it in `infrastructure/base/room-broker/kustomization.yaml`. Then admit the scraper: the `maku` chart's own policies open `:9090` only to `networkPolicies.kubernetes.metricsFrom`. Read `infrastructure/base/room-broker/helmrelease.yaml:45-60` and, if `metricsFrom` is unset or does not name vmagent, add:

```yaml
      kubernetes:
        metricsFrom:
          - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: observability}}
            podSelector: {matchLabels: {app.kubernetes.io/name: vmagent}}
```

Confirm both pods expose a port named `metrics` (`helm template` the `maku` chart with the release's values and `yq 'select(.kind == "Deployment") | .metadata.name + " " + (.spec.template.spec.containers[].ports[] | select(.name == "metrics") | .containerPort | tostring)'`); use the names the render prints.

- [ ] **Step 5: Move the run meter to the upstream names.** In `tooling/base/agent-factory/helm-values-configmap.yaml`, replace the comment at `:154-155` and the `query` at `:162`:

```yaml
        # The model gateway's token series (agent-gateway/model-gateway), under agentgateway's own
        # names, keyed by the run's verified subject.
```

```yaml
          query: 'sum by (ar_agent, gen_ai_request_model, gen_ai_token_type, pod) (agentgateway_gen_ai_client_token_usage_sum{job="model-gateway", namespace="agent-gateway", ar_agent=~"system:serviceaccount:agents:run-.+", gen_ai_token_type=~"input|input_cache_read|input_cache_write|output"})'
```

The factory's meter prices the upstream token types (Maku's `internal/factory/meter`, `TestRecordedAgentgatewayReply`). Confirm at `<V>`:

```bash
gh api "repos/Smana/maku/contents/internal/factory/meter?ref=v<V>" --jq '.[].name' | head -20
gh search code --repo Smana/maku 'input_cache_read' --json path --jq '.[].path' | grep 'internal/factory/meter'
```

Expected: at least one file of `internal/factory/meter` names `input_cache_read`. If none does, stop: the meter would misprice cache tokens, and the relabelling must stay until a Maku release reads the upstream types.

- [ ] **Step 6: Update the other readers.**

| File | Change |
|---|---|
| `scripts/ops/github/cohort-row.py:66-73` | the query reads `agentgateway_gen_ai_client_token_usage_sum{job="model-gateway", namespace="agent-gateway", …, gen_ai_token_type=~"input\|input_cache_read\|output"}`, and `by.get("cached_input", 0)` becomes `by.get("input_cache_read", 0)`; the comment at `:39` names `input_cache_read` |
| `scripts/ci/tests/test-cohort-row.py:54-61` | the expected query fragment and the fixture's token type follow |
| `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:207` | the fixture's `query` reads `agentgateway_gen_ai_client_token_usage_sum` |
| `scripts/ops/cost-crosscheck.py:163` | unchanged: it selects `namespace!="agent-gateway"`, the Envoy AI Gateway's native series. Add a comment saying so |
| `scripts/ops/k8s/agentgateway-poc-live-check.sh` | read it; if it greps the relabelled names on the proxy's `/metrics`, it never matched them there (the proxy emits upstream names): fix or leave as it reads |

Run `python3 scripts/ci/tests/test-cohort-row.py` — Expected: its own `OK` line.

- [ ] **Step 7: Run the test.** `python3 scripts/ci/tests/test-agent-dashboards-deployed.py` — Expected: the two scrape checks pass.

- [ ] **Step 8: Commit.** `git add infrastructure tooling scripts && git commit -m "refactor(agent-gateway): scrape agentgateway under its own names, with the chart's job labels"`

---

## Task 4: thin dashboards

**Files:**
- Rewrite: `observability/base/agent-platform/grafana-dashboard-{agents-overview,agent-factory,agent-room,agent-run,agent-identity,agent-fleet,agent-gateway}.yaml`
- Create: `observability/base/agent-platform/grafana-dashboard-agents-nodepool.yaml`
- Modify: `observability/base/agent-platform/grafana-folder.yaml`, `kustomization.yaml`

**Interfaces:**
- Consumes: Task 2's ConfigMaps `maku-dashboard-<uid>` in `agent-system`, key `<uid>.json`.
- Produces: seven `GrafanaDashboard` objects in `agent-system` with the unchanged uids; `GrafanaDashboard/agents-nodepool` (uid `agents-nodepool`).

- [ ] **Step 1: Save the node-pool panel.** Before overwriting the fleet file, copy its one platform panel:

```bash
python3 -I - <<'EOF'
import json, yaml
d = yaml.safe_load(open("observability/base/agent-platform/grafana-dashboard-agent-fleet.yaml"))
b = json.loads(d["spec"]["json"])
p = next(p for p in b["panels"] if p.get("title", "").startswith("agents-gvisor pool usage"))
print(json.dumps(p, indent=2))
EOF
```

Expected: the panel (id 8, `karpenter_nodepools_usage` over `karpenter_nodepools_limit`).

- [ ] **Step 2: Write the seven thin objects.** Each file becomes this, with `<uid>` replaced (shown for `agent-run`):

```yaml
# The run page, from the agent-factory chart (ConfigMap maku-dashboard-agent-run, rendered by the
# umbrella release with monitoring.dashboards.enabled). The uid is unchanged, so every link to
# /d/agent-run keeps working. This object lives beside the ConfigMap: a configMapRef reads its own
# namespace, and allowCrossNamespaceImport lets the Grafana of observability import it.
apiVersion: grafana.integreatly.org/v1beta1
kind: GrafanaDashboard
metadata:
  name: agent-run
  namespace: agent-system
spec:
  allowCrossNamespaceImport: true
  folderRef: "agents"
  instanceSelector:
    matchLabels:
      dashboards: "grafana"
  configMapRef:
    name: maku-dashboard-agent-run
    key: agent-run.json
```

Write all seven with one loop, then read each:

```bash
for uid in agents-overview agent-factory agent-room agent-run agent-identity agent-fleet agent-gateway; do
  cat >"observability/base/agent-platform/grafana-dashboard-$uid.yaml" <<EOF
# The $uid dashboard, from the agent-factory chart (ConfigMap maku-dashboard-$uid, rendered by the
# umbrella release with monitoring.dashboards.enabled). The uid is unchanged, so every link to
# /d/$uid keeps working. This object lives beside the ConfigMap: a configMapRef reads its own
# namespace, and allowCrossNamespaceImport lets the Grafana of observability import it.
apiVersion: grafana.integreatly.org/v1beta1
kind: GrafanaDashboard
metadata:
  name: $uid
  namespace: agent-system
spec:
  allowCrossNamespaceImport: true
  folderRef: "agents"
  instanceSelector:
    matchLabels:
      dashboards: "grafana"
  configMapRef:
    name: maku-dashboard-$uid
    key: $uid.json
EOF
done
```

The chart also renders `maku-dashboard-upkeep-routines`, which this repository never had: add an eighth object for it the same way (`grafana-dashboard-upkeep-routines.yaml`), list it in the kustomization, and add `"upkeep-routines"` to `UIDS` in `test-agent-dashboards-deployed.py`.

- [ ] **Step 3: Keep the node-pool panel.** Create `observability/base/agent-platform/grafana-dashboard-agents-nodepool.yaml`:

```yaml
# This platform's own panel, kept out of the chart: the agents-gvisor Karpenter pool against its
# limit (AgentGvisorPoolNearLimit). Only a cluster that runs Karpenter has these series; elsewhere
# the panel reads not applicable. It carries the agents tag, so it joins every agents dashboard's
# top bar. $${…} survives Flux's postBuild substitution.
apiVersion: grafana.integreatly.org/v1beta1
kind: GrafanaDashboard
metadata:
  name: agents-nodepool
  namespace: agent-system
spec:
  allowCrossNamespaceImport: true
  folderRef: "agents"
  instanceSelector:
    matchLabels:
      dashboards: "grafana"
  json: |
    {
      "title": "Agents node pool",
      "uid": "agents-nodepool",
      "tags": ["agents"],
      "schemaVersion": 39,
      "time": {"from": "now-24h", "to": "now"},
      "links": [
        {"title": "Agents", "type": "dashboards", "tags": ["agents"], "asDropdown": false, "includeVars": true, "keepTime": true, "icon": "dashboard"}
      ],
      "templating": {"list": [{"name": "datasource", "type": "datasource", "query": "prometheus"}]},
      "panels": [
        {"id": 1, "type": "timeseries", "title": "agents-gvisor pool usage over limit",
         "description": "How much of the agents-gvisor Karpenter pool's CPU and memory limit is in use (AgentGvisorPoolNearLimit). A cluster without Karpenter reads not applicable.",
         "gridPos": {"x": 0, "y": 0, "w": 24, "h": 9},
         "fieldConfig": {"defaults": {"unit": "percentunit", "min": 0, "max": 1, "noValue": "not applicable (no Karpenter on this cluster)"}, "overrides": []},
         "datasource": {"type": "prometheus", "uid": "$${datasource}"},
         "targets": [{"refId": "A", "legendFormat": "{{resource_type}}", "expr": "sum by (resource_type) (karpenter_nodepools_usage{nodepool=\"agents-gvisor\"}) / sum by (resource_type) (karpenter_nodepools_limit{nodepool=\"agents-gvisor\"})"}]}
      ]
    }
```

- [ ] **Step 4: Move the folder and list the files.** In `grafana-folder.yaml`, change `metadata.namespace` to `agent-system`. In `kustomization.yaml`, add `grafana-dashboard-agents-nodepool.yaml` and `grafana-dashboard-upkeep-routines.yaml`.

Check that nothing else names the folder object where it was:

```bash
grep -rn "folderRef: \"agents\"\|folderRef: agents" --include=*.yaml . | grep -v "observability/base/agent-platform"
```

Expected: no output. If another dashboard uses the folder from `observability`, keep a `GrafanaFolder` there too, with the same `spec.title`, and say so in the pull request: whether two folder objects of one title merge in Grafana is not confirmed (see the last section).

- [ ] **Step 5: Run the test.** `python3 scripts/ci/tests/test-agent-dashboards-deployed.py` — Expected: every dashboard check passes; only the alert check still fails.

- [ ] **Step 6: Commit.** `git add observability scripts && git commit -m "refactor(observability): the agent dashboards point at the chart's ConfigMaps"`

---

## Task 5: the four platform alerts, and nothing else

**Files:**
- Create: `observability/base/agent-platform/vmrule-platform.yaml`
- Delete: `observability/base/agent-platform/vmrule.yaml`, `vmrule-logs.yaml`, `vmrule-rooms.yaml`, `vmrule-agent-factory.yaml`
- Modify: `observability/base/agent-platform/kustomization.yaml`

**Interfaces:**
- Consumes: Task 3's upstream names and `job` labels; the chart's `PrometheusRule/maku` and `VMRule/maku-logs` for everything else.
- Produces: `VMRule/agent-platform` with exactly `AgentGvisorPoolNearLimit`, `RoomLogDiskFilling`, `PolicyBotUnavailable`, `AnthropicFleetNearCap`.

- [ ] **Step 1: Check the chart covers every alert that leaves.**

```bash
have="$(yq ea -r 'select(.kind == "PrometheusRule" or .kind == "VMRule") | .spec.groups[].rules[] | .alert // ""' "$dir/out.yaml" | sort -u)"
here="$(yq ea -r '.spec.groups[].rules[] | .alert // ""' observability/base/agent-platform/vmrule*.yaml | sort -u)"
comm -23 <(echo "$here") <(echo "$have")
```

Expected: exactly the four kept names. Any other name printed is an alert that would be lost: stop and report it against the Maku release, do not keep a fifth rule here.

- [ ] **Step 2: Write the kept rules.** Create `observability/base/agent-platform/vmrule-platform.yaml`. Copy the three unchanged rules whole, annotations included, from the files being deleted (`AgentGvisorPoolNearLimit` from `vmrule.yaml` group `agent-platform`; `RoomLogDiskFilling` from `vmrule-rooms.yaml`; `PolicyBotUnavailable` from `vmrule-agent-factory.yaml`), under this header, and set `AgentGvisorPoolNearLimit`'s `dashboard` to `https://grafana.${private_domain_name}/d/agents-nodepool`:

```yaml
# This platform's own alerts about the agent factory: a Karpenter node pool, the rooms database's
# disk, the merge gate's policy bot, and this platform's Anthropic budget. Every product alert
# comes from the agent-factory chart (PrometheusRule agent-system/maku, VMRule agent-system/maku-logs),
# turned on in tooling/base/agent-factory/helm-values-configmap.yaml.
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMRule
metadata:
  name: agent-platform
  namespace: observability
spec:
  groups:
    - name: agent-platform
      rules:
```

then the three copied rules, then the rewritten fourth:

```yaml
        # B6's mirror in USD (infrastructure/base/agent-gateway/ratelimit.yaml: 10M reference tokens
        # = $17 a day), before it refuses. The model gateway prices each call from its catalog and
        # counts it: no join with a price table. A run's series is born holding its first priced
        # call, which increase() alone would drop.
        - alert: AnthropicFleetNearCap
          expr: sum((max_over_time(agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model=~"claude-.*"}[24h]) unless agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model=~"claude-.*"} offset 24h) or increase(agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model=~"claude-.*"}[24h])) > 13.6
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "internal runs spent {{ $value | humanize }} USD on Anthropic in 24h, over 80 % of B6 ($17)"
            description: "In shadow nothing is refused; with agent-ratelimit's SHADOW_MODE false, B6 refuses internal calls past $17. Find the noisiest internal run on the gateway dashboard and revoke it if needed: kubectl annotate agentrun -n agents <name> agents.ogenki.io/revoked=budget-run"
            runbook_url: "https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/04-gateway-secrets-budgets.md"
            dashboard: "https://grafana.${private_domain_name}/d/agent-gateway"
```

- [ ] **Step 3: Delete the four old files and fix the kustomization.**

```bash
git rm observability/base/agent-platform/vmrule.yaml observability/base/agent-platform/vmrule-logs.yaml observability/base/agent-platform/vmrule-rooms.yaml observability/base/agent-platform/vmrule-agent-factory.yaml
```

In `kustomization.yaml`, replace the four `vmrule*.yaml` lines with `- vmrule-platform.yaml`.

- [ ] **Step 4: Run the test and the rule validation.**

```bash
python3 scripts/ci/tests/test-agent-dashboards-deployed.py
task vmrules
```

Expected: the first prints `agent dashboards and alerts come from the chart`; the second passes on the one remaining file.

- [ ] **Step 5: Commit.** `git add -A observability && git commit -m "refactor(observability): keep the four platform alerts; the chart owns the product alerts"`

---

## Task 6: the LLM gateway's rule reads its own gateway only

**Files:**
- Modify: `infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml` (`FrontierSpendGuardTripped`)

**Interfaces:**
- Consumes: nothing.
- Produces: `FrontierSpendGuardTripped` scoped to `namespace="envoy-gateway-system"`.

- [ ] **Step 1: Confirm the namespace label of the Envoy AI Gateway's series.**

```bash
grep -rn "envoy-gateway-system" infrastructure/base/envoy-ai-gateway/vmscrape.yaml scripts/ci/tests/test-agent-cost-crosscheck-alerts.sh | head -5
```

Expected: the scrape's namespace selector and a test fixture naming `namespace="envoy-gateway-system"`.

- [ ] **Step 2: Add the filter.** In `FrontierSpendGuardTripped`'s `expr`, change the selector to:

```yaml
              sum(increase(gen_ai_client_token_usage_sum{namespace="envoy-gateway-system", gen_ai_original_model=~"tier-frontier|claude-.*", gen_ai_token_type=~"input|output"}[24h])) > 20e6
```

and add to the rule's comment: "Scoped to the Envoy AI Gateway's namespace: the agents' gateways emit `agentgateway_*` series since the relabelling was removed, and this filter keeps a future gateway under the same name out of the human budget."

- [ ] **Step 3: Run its tests.** `ls scripts/ci/tests | grep -i "llm\|frontier\|prices"` and run each one printed, then `task vmrules`. Expected: all pass; a test that built the alert's series without a namespace label now needs `namespace="envoy-gateway-system"` on them.

- [ ] **Step 4: Commit.** `git add infrastructure scripts && git commit -m "fix(llm-gateway): scope the frontier spend guard to the Envoy AI Gateway's namespace"`

---

## Task 7: trace the model gateway

**Files:**
- Modify: `infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml` (values)
- Modify: `observability/base/agent-platform/agent-traces-collector.yaml:290-298` (the collector's policy)
- Modify: `infrastructure/base/agent-gateway/model-gateway/network-policy.yaml` if the proxy's egress is held there
- Modify: `scripts/ci/tests/test-agent-observability.py` (one check)

**Interfaces:**
- Consumes: the `maku-gateway` chart's `tracing` values (release `<V>`); `ReferenceGrant/agent-gateway-traces`, which already covers every `AgentgatewayPolicy` of `agent-gateway`.
- Produces: model-call spans from `model-gateway`, service name `model-gateway`, in the collector.

- [ ] **Step 1: Write the failing check.** In `scripts/ci/tests/test-agent-observability.py`, beside the check that the collector admits `agent-router` (search the file for `gateway-name`), add:

```python
    model_gw = {"io.kubernetes.pod.namespace": "agent-gateway", "gateway.networking.k8s.io/gateway-name": "model-gateway"}
    check(any(model_gw == e.get("matchLabels") for rule in cnp["spec"]["ingress"] if "4317" in str(rule.get("toPorts"))
              for e in rule.get("fromEndpoints", [])),
          "the trace collector admits the model gateway on 4317")
    mg = find("infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml", "HelmRelease", "model-gateway")
    tracing = mg.get("spec", {}).get("values", {}).get("tracing", {})
    check(tracing.get("backendRef") == {"name": "agent-traces-collector", "namespace": "observability", "port": 4317},
          "the model gateway traces to the agent traces collector")
```

Use the names the file already has for the collector's policy object and its `find` helper (`cnp` above stands for the `CiliumNetworkPolicy/agent-traces-collector` document the file loads).

- [ ] **Step 2: Run it and see it fail.** `python3 scripts/ci/tests/test-agent-observability.py` — Expected: the two new messages.

- [ ] **Step 3: Admit the model gateway.** In `agent-traces-collector.yaml`, in the ingress rule for port 4317 (`:290-302`), add after the agent router's entry:

```yaml
        # The model gateway (maku-gateway), which the runs' model calls cross.
        - matchLabels:
            io.kubernetes.pod.namespace: agent-gateway
            gateway.networking.k8s.io/gateway-name: model-gateway
```

- [ ] **Step 4: Turn tracing on.** In `model-gateway/helmrelease.yaml`, under `values:`:

```yaml
    # Every model call is traced (no sampling), a child of the run's traceparent: the run page's
    # traces then hold the model calls. The ReferenceGrant observability/agent-gateway-traces lets
    # this namespace's policies name the collector.
    tracing:
      backendRef: {name: agent-traces-collector, namespace: observability, port: 4317}
      collector:
        podLabels: {app.kubernetes.io/name: agent-traces-collector, app.kubernetes.io/instance: agent-traces}
```

Then check the proxy may dial out: `grep -n "4317\|agent-traces" infrastructure/base/agent-gateway/model-gateway/network-policy.yaml infrastructure/base/agent-gateway/network-policy.yaml`. The chart's own policy opens the collector from `tracing.collector.podLabels`; if this platform holds the model gateway's egress in its own `CiliumNetworkPolicy` instead (the release sets `networkPolicy.mode: none`), add an egress rule there to the collector's pods on 4317, shaped as the agent router's.

- [ ] **Step 5: Run to pass.** `python3 scripts/ci/tests/test-agent-observability.py` — Expected: its `OK` line, once Task 8 has updated the rest of this test.

- [ ] **Step 6: Commit.** `git add infrastructure observability scripts && git commit -m "feat(model-gateway): trace model calls to the agent traces collector"`

---

## Task 8: shrink or delete the tests that read the copies

**Files:**
- Delete or modify: the tests in the table below
- Modify: `docs/runbooks/agent-factory/04-gateway-secrets-budgets.md`, `07-end-to-end.md`, `08-observability.md`

**Interfaces:**
- Consumes: Task 1's `test-agent-dashboards-deployed.py`.
- Produces: `task test` green.

- [ ] **Step 1: List what breaks.**

```bash
task test 2>&1 | grep -E "^(FAIL|not ok|ERROR)|No such file" | sort -u
grep -rln "observability/base/agent-platform\|grafana-dashboard-agent\|vmrule" scripts/ci scripts/ops
```

Expected: the files of the table below. A file the `grep` prints that the table lacks reads a deleted copy too: decide it by the same rule (the chart tests product behaviour; this repository tests that the chart is deployed and its own four alerts) and add a row to the pull request.

- [ ] **Step 2: Apply the table.**

| Test | Action | Reason |
|---|---|---|
| `test-agent-dashboard-conventions.py` | Delete | It checks the panels' reading conventions on JSON this repository no longer holds. The chart's `tests/monitoring/dashboards.py` holds units, ranges and descriptions for the same panels |
| `test-agent-dashboard-queries.sh` | Delete | It evaluates queries read from the deleted JSON. The chart's `dashboards.py` evaluates the same behaviour (runs by phase, room spend, spend by model) under promtool |
| `test-agent-identity-dashboard.py` | Delete | One principal, never ranked: now held by the chart's identity checks |
| `test-agent-identity-queries.sh` | Delete | The identity panels' queries, evaluated in the chart |
| `test-agent-runs-phase.sh` | Delete | The latest-phase join is the chart's recording rule `maku:run_phase`, tested in `tests/monitoring/recording.test.yaml` |
| `test-agent-cost-rules.sh` | Shrink | Keep the two cases on `AnthropicFleetNearCap`, read from `vmrule-platform.yaml`, with series named `agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model="claude-opus-5-5"}`: 5 USD in a day does not fire, 14 USD does, a `glm-*` model never counts. Drop the Cost panel case and the `AgentMeterInputExcludesCache` case (the chart's) and the `llm-gateway-prices` join |
| `test-agent-class-paused-alert.sh` | Shrink | `AgentFactoryClassPausedLong` is the chart's rule. Keep only the half no chart test can hold: the live classes of this repository's factory config (`scripts/ci/factory_config.py`) appear in the rule the release renders. Read the rule from a `helm template` of the pinned chart with this repository's values when `helm` and the chart are available, else `SKIP` with exit 77 and say why |
| `test-agent-observability.py` | Shrink | Keep: the collector keeps metadata only, takes no run id from a span, is admitted and admits the two gateways (Task 7), kube-state-metrics reads AgentRuns. Delete: the block that checks the relabelling in `vmpodscrape.yaml` (`:201-260`), replaced by one check that the file holds no `metricRelabelConfigs`; and the checks that the dashboards' JSON is wired to the collector, replaced by `test-agent-dashboards-deployed.py` |
| `test-agent-alert-annotations.sh` | Shrink | It globs `vmrule*.yaml`: it now reads `vmrule-platform.yaml` alone and holds the four kept alerts to a runbook that exists and a dashboard link. No code change is needed unless it asserts a minimum number of alerts: read `:46-79` and lower it |
| `test-agent-cache-alerts.sh` | Delete | The cache alerts are the chart's, tested in its `gateway.test.yaml` on the upstream names |
| `test-agent-cost-crosscheck-alerts.sh` | Delete | The cross-check record and alert are the chart's, tested in its `gateway.test.yaml` |
| `test-agent-coordination-alerts.sh`, `test-agent-factory-budget-alerts.sh`, `test-agent-factory-slack-alerts.sh`, `test-agent-merge-regression-alert.sh`, `test-room-webhook-alerts.sh` | Delete | Each evaluates a product alert read from a deleted file; the chart's `tests/monitoring/*.test.yaml` evaluates the same alert |
| `test-agent-traces-filter.sh`, `test-agent-prices.sh`, `test-agent-repo-files.py` | Read, then keep | They name the directory for the collector, the generated price rules and the protected-files list: update a path or a file list only if Step 1 shows them failing |
| `scripts/ci/host-profile.sh`, `scripts/ci/gen-prices.py`, `scripts/ci/tests/fixtures/resolved-classes-*.json` | Read, then keep | They name the directory or a rule file as data: update a deleted file's name where one appears |

For each deleted test, check no list names it: `grep -rn "<file name>" scripts taskfile.yaml .github docs | grep -v "docs/superpowers"`.

- [ ] **Step 3: Update the runbooks.** In runbooks 04, 07 and 08: every PromQL or LogsQL example that reads `gen_ai_client_token_usage_*`, `gen_ai_server_request_duration_seconds_*`, `cached_input`, `cache_creation_input` or `gen_ai_provider_name` for the agents' gateways moves to `agentgateway_gen_ai_client_token_usage_*`, `agentgateway_gen_ai_server_request_duration_*`, `input_cache_read`, `input_cache_write`, `gen_ai_system`, with `job="model-gateway", namespace="agent-gateway"`. An example about the Envoy AI Gateway keeps its names. In runbook 08, replace the section that describes the dashboards' files with: where they come from (the chart, turned on in `tooling/base/agent-factory/helm-values-configmap.yaml`), how to change one (a Maku pull request, then a release pin here), what stays here (the four alerts, the node-pool dashboard), and a checklist for the next live session: each logs panel and each traces panel of the run and gateway pages opened once and showing data, with the date and the cluster. Runbook 14 is a dated session record: leave it.

```bash
grep -rn "gen_ai_client_token_usage\|cached_input\|cache_creation_input\|gen_ai_provider_name" docs/runbooks/agent-factory/0[478]-*.md
```

Expected: only lines about the Envoy AI Gateway.

- [ ] **Step 4: Run the suites.** `task test && task vmrules && task links` — Expected: all pass.

- [ ] **Step 5: Commit.** `git add -A scripts docs && git commit -m "test: this repository tests that the chart's dashboards are deployed, and its own four alerts"`

---

## Task 9: the gate, and what to look at in the next live session

- [ ] **Step 1: Rebase and run the whole gate.**

```bash
git fetch origin && git rebase origin/main
task check
```

Expected: exit 0. `task check` builds the composite of the host at `HOST_REF` with this tree and runs the host's `validate-manifests.sh` on it: a `GrafanaDashboard` in `agent-system`, a `PrometheusRule` from the chart and the new scrapes are validated there. A failure in `check-ai-boundary.py` or `check-sources.sh` names the object: no child of this plan changes its `sourceRef`.

- [ ] **Step 2: Check nothing reads a relabelled name any more.**

```bash
grep -rn "gen_ai_client_token_usage\|gen_ai_server_request_duration_seconds" --include=*.yaml --include=*.py --include=*.sh . \
  | grep -v "^./docs/\|^./.host\|^./.composite\|envoy\|llm-gateway\|apps/base/ai/llm\|cost-crosscheck"
```

Expected: no output.

- [ ] **Step 3: Open the pull request.** Title `refactor(observability): load the agent dashboards and alerts from Maku's chart`. Body, short: the chart version `<V>`; what was deleted (seven inline dashboards, four rule files, the relabelling, the tests of Task 8 with one line of reason each); what stays (four alerts, the node-pool dashboard); `task check`'s exit code; and the live checks below, not yet done.

- [ ] **Step 4: Record the live checks for the next session.** They are not offline work; add them to the session's ledger:

| Check | Pass when |
|---|---|
| The eight chart dashboards and `agents-nodepool` appear in the `agents` folder, once each | Grafana lists nine, no duplicate, each with its old uid |
| A link by uid from the room page opens the run page | `/d/agent-run?var-run=<id>` opens |
| `vmalert` evaluates the chart's groups | The eight `maku-*` groups and `maku-logs` are listed, none failing |
| The run meter still prices a run | A run's cost on the run page matches the ledger after the scrape change |
| The model gateway's spans reach the collector | The run page's traces hold a model call |
| Each logs and traces panel shows data | Recorded in runbook 08's checklist |

---

## Not confirmed while planning

| Item | Why | Where it is settled |
|---|---|---|
| The chart version `<V>` | Step 1 of the Maku plan is not merged or released yet | "Depends on", first row |
| Whether grafana-operator resolves `folderRef` only within the dashboard's namespace | Not verifiable offline | Task 4, Step 4; the first live check |
| Whether the host's VictoriaMetrics operator converts `PrometheusRule` objects and has the CRD | The host profile was not built while planning | Task 2, Step 3 |
| Whether the meter at `<V>` prices `input_cache_read` and `input_cache_write` | Read from the chart's comments, not from the meter's code at that tag | Task 3, Step 5 |
| The `metrics` port names of the run controller and egress proxy pods, and whether the broker release already admits vmagent | The `maku` chart was not rendered with this repository's values | Task 3, Step 4 |
| Whether the Slack App is deployed on every cluster | `tooling/base/agent-factory/slack-app/` is a base; overlays were not read | Task 2, Step 1 |
| `AnthropicFleetNearCap` on the gateway's priced counter against the old token-times-price figure | Same catalog by design, not compared on live data | The fourth live check |

## Local execution evidence (2026-12-03)

| Fact | Measured result |
|---|---|
| Base | `origin/main` at `8e743b9`; implementation in an isolated worktree |
| Released chart dependency | `agent-factory` 0.59.0 and 0.59.1 expose only `serviceMonitor`, `prometheusRule` and `dashboards` under `monitoring`; neither has `alsoCover`, external gateway settings, collector job or rate-limit settings. `maku-gateway` 0.59.0 and 0.59.1 have no `tracing` value. Tasks 1–5, the release-dependent part of 7, and 8–9 cannot be integrated without the forbidden tag/release |
| Host conversion | Host chart `victoria-metrics-k8s-stack` 0.99.1 defaults were rendered from the configured repository: `victoria-metrics-operator.enabled: true`, `crds.plain: true`, and `operator.disable_prometheus_converter: false`. No host change is needed for PrometheusRule conversion |
| Independent Task 6 | Completed test-first. `FrontierSpendGuardTripped` selects `namespace="envoy-gateway-system"`; promtool proves 30M matching tokens in `agent-gateway` do not fire and the same Envoy series does. `task vmrules` parses 151 PromQL expressions, with only the two expected LogsQL groups skipped |
| Independent Task 7 network part | Completed test-first. Collector ingress admits `agent-gateway/model-gateway` on 4317 beside `agent-router` and the factory. The release-dependent `model-gateway` HelmRelease tracing values are not set |
| Direct-connection slice 1 | Smana/maku PR #893 remains design/plans only; no implementation PR is available. Step 2 was not started |
| Screenshot and live proof | Not attempted: no cluster access is permitted |

## Integrated local execution evidence (supersedes the earlier release stop)

| Fact | Measured result |
|---|---|
| Local chart override | `AGENT_FACTORY_CHART=/home/smana/Sources/maku-observability-convergence-integration/charts/agent-factory` renders this repository's exact umbrella values. Production OCI and image pins remain unchanged; no tag, digest or release was fabricated |
| Restructured dashboards | Seven chart ConfigMaps: overview, factory, room, run, identity, gateway/MCP and upkeep. The Fleet GrafanaDashboard is deleted; its replacement destinations come from Maku step 2 |
| Rules | The render has all eight expected recording/component groups and 61 applicable product alerts. Four datasource-dependent chart rules are absent under these platform values. The chart's complete inventory covers all 50 product alerts removed here; exactly four platform alerts remain |
| Tracing | Model gateway and both broker MCP servers are configured for the collector. Collector ingress admits both gateways, the broker and factory with no broader peer |
| Offline integration suite | With the local chart override, `task test` reports 67 passed, 0 skipped, 0 failed. The class-paused check renders the chart and proves its selector covers this repository's live class |
| Remaining release integration | Move the Maku chart and image pins only when a real release carrying these local commits exists. This is a release-pin follow-up, not a reason to leave the consumption implementation unwritten |
| Live-only | Grafana import/folder behavior, vmalert evaluation, logs/traces panel contents, real span propagation and ledger-versus-gateway cost remain next-session checks in runbook 08 |
