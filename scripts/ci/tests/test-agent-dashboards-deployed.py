#!/usr/bin/env python3
# requires: python3
"""Product dashboards and alerts come from Maku's agent-factory chart.

Set AGENT_FACTORY_CHART to a local chart directory to also render the exact integrated chart and
verify its ConfigMaps, rule groups and product alert inventory without requiring an OCI release.
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

try:
    import yaml
except ImportError:
    print("SKIP: pyyaml not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
DIR = ROOT / "observability/base/agent-platform"
UIDS = ["agents-overview", "agent-factory", "agent-room", "agent-run", "agent-identity", "agent-gateway", "upkeep-routines"]
KEPT = {"AgentGvisorPoolNearLimit", "RoomLogDiskFilling", "PolicyBotUnavailable", "AnthropicFleetNearCap"}
GROUPS = {"maku-recording", "maku-rooms", "maku-factory", "maku-run-path", "maku-slack", "maku-gateway", "maku-budgets", "maku-traces"}
REQUIRED_CHART_ALERTS = {
    "AgentBudgetRefused", "AgentBudgetShadowOverrun", "AgentCacheReadShareLow", "AgentCacheReadZero",
    "AgentFleetTokenSpendHigh", "AgentRunTokenSpendHigh", "AgentRateLimitDown", "AgentGatewayMCPErrorRatioHigh",
    "AgentTraceCollectorDropping", "AgentModelRefusalsHigh", "AgentCacheMarkerMissing",
}
errors = []


def docs(rel):
    return [d for d in yaml.safe_load_all((ROOT / rel).read_text()) if d]


def check(ok, message):
    if not ok:
        errors.append(message)


values = yaml.safe_load(next(d for d in docs("tooling/base/agent-factory/helm-values-configmap.yaml")
                             if d.get("kind") == "ConfigMap")["data"]["values.yaml"])
mon = values.get("monitoring", {})
check(mon.get("dashboards", {}).get("enabled") is True, "monitoring.dashboards.enabled is true")
check(mon.get("prometheusRule", {}).get("enabled") is True, "monitoring.prometheusRule.enabled is true")
check(sorted(mon.get("alsoCover", [])) == ["gateway", "rooms", "run-path", "slack"], "monitoring.alsoCover covers externally installed components")
check(mon.get("gateway") == {"name": "model-gateway", "namespace": "agent-gateway"}, "monitoring.gateway names agent-gateway/model-gateway")
check(mon.get("dashboards", {}).get("logs", {}).get("type") == "victorialogs", "VictoriaLogs is configured")
check(mon.get("dashboards", {}).get("traces", {}).get("uid") == "VictoriaTraces", "VictoriaTraces is configured")
check(mon.get("traces", {}).get("collectorJob") == "agent-traces-collector", "the collector job is configured")
check(mon.get("rateLimit") == {"domain": "agent-router", "podPrefix": "agent-ratelimit"}, "the rate limiter is configured")
check(values.get("maku", {}).get("networkPolicies", {}).get("mode") == "kubernetes", "the monitoring network mode matches the broker")
check(values.get("maku", {}).get("runs", {}).get("namespace", "agents") == "agents", "the runs namespace is agents")
check(values.get("maku", {}).get("broker", {}).get("publicURL") == values["maku-factory"]["config"]["roomsURL"],
      "the dashboard room links use the factory's public rooms URL")
check("agentgateway_gen_ai_client_token_usage_sum" in values["maku-factory"]["config"]["meter"]["query"], "the meter reads upstream agentgateway names")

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
    check(spec.get("configMapRef") == {"name": f"maku-dashboard-{uid}", "key": f"{uid}.json"}, f"{uid}: configMapRef names the chart ConfigMap")
    check(d["metadata"].get("namespace") == "agent-system", f"{uid}: beside the ConfigMap in agent-system")
    check(spec.get("allowCrossNamespaceImport") is True, f"{uid}: cross-namespace import is enabled")
    check(spec.get("folderRef") == "agents", f"{uid}: in the agents folder")
extra = set(seen) - set(UIDS) - {"agents-nodepool"}
check(not extra, f"dashboards this repository still owns: {sorted(extra)}")
check("json" in seen.get("agents-nodepool", {}).get("spec", {}), "agents-nodepool stays inline")

alerts = set()
for path in sorted(DIR.glob("vmrule*.yaml")):
    for d in docs(path.relative_to(ROOT)):
        for g in d.get("spec", {}).get("groups", []):
            alerts |= {r["alert"] for r in g["rules"] if "alert" in r}
check(alerts == KEPT, f"platform alerts are {sorted(KEPT)}, got {sorted(alerts)}")

scrapes = (ROOT / "infrastructure/base/agent-gateway/vmpodscrape.yaml").read_text()
check("metricRelabelConfigs" not in scrapes, "the gateway scrapes rename no metric")
for d in docs("infrastructure/base/agent-gateway/vmpodscrape.yaml"):
    name = d["metadata"]["name"]
    relabels = [r for e in d["spec"]["podMetricsEndpoints"] for r in e.get("relabelConfigs", [])]
    check({"targetLabel": "job", "replacement": name} in relabels, f"VMPodScrape {name}: job={name}")

mg = next(d for d in docs("infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml") if d.get("kind") == "HelmRelease")
tracing = mg.get("spec", {}).get("values", {}).get("tracing", {})
check(tracing.get("backendRef") == {"name": "agent-traces-collector", "namespace": "observability", "port": 4317}, "the model gateway traces to the collector")
broker = next(d for d in docs("infrastructure/base/room-broker/helmrelease.yaml") if d.get("kind") == "HelmRelease")
btracing = broker.get("spec", {}).get("values", {}).get("broker", {}).get("tracing", {})
check(btracing.get("otlpEndpoint") == "agent-traces-collector.observability.svc.cluster.local:4317", "the broker traces both MCP servers to the collector")

chart = os.environ.get("AGENT_FACTORY_CHART")
if chart:
    with tempfile.TemporaryDirectory() as tmp:
        values_path = pathlib.Path(tmp) / "values.yaml"
        values_path.write_text(yaml.safe_dump(values))
        rendered = subprocess.run(["helm", "template", "agent-factory", chart, "-n", "agent-system", "-f", str(values_path)],
                                  check=True, text=True, capture_output=True).stdout
    objects = [d for d in yaml.safe_load_all(rendered) if d]
    dashboard_names = {d["metadata"]["name"] for d in objects if d.get("kind") == "ConfigMap" and d["metadata"]["name"].startswith("maku-dashboard-")}
    check(dashboard_names == {f"maku-dashboard-{uid}" for uid in UIDS}, f"local chart dashboards: {sorted(dashboard_names)}")
    dashboards = {}
    for d in objects:
        if d.get("kind") == "ConfigMap" and d["metadata"]["name"] in dashboard_names:
            key = next(key for key in d["data"] if key.endswith(".json"))
            dashboards[key.removesuffix(".json")] = json.loads(d["data"][key])
            check("http://localhost:8080" not in d["data"][key], f"{key}: no localhost links")
    room_links = [link.get("url") for link in dashboards["agent-room"]["links"] if link.get("title") == "Room page"]
    check(room_links == ["https://rooms.${private_domain_name}/r/${room}"], f"agent-room Room page links: {room_links}")
    run_links = [
        link.get("url")
        for panel in dashboards["agent-run"]["panels"]
        for override in panel.get("fieldConfig", {}).get("overrides", [])
        for prop in override.get("properties", [])
        if prop.get("id") == "links"
        for link in prop.get("value", [])
        if link.get("title") == "Open the room"
    ]
    check(run_links == ["https://rooms.${private_domain_name}/r/${__value.text}"], f"agent-run Open the room links: {run_links}")
    chart_alerts = set()
    groups = set()
    for d in objects:
        if d.get("kind") in ("PrometheusRule", "VMRule"):
            for g in d.get("spec", {}).get("groups", []):
                groups.add(g["name"])
                chart_alerts |= {r["alert"] for r in g.get("rules", []) if "alert" in r}
    check(GROUPS <= groups, f"local chart groups miss {sorted(GROUPS - groups)}")
    check(REQUIRED_CHART_ALERTS <= chart_alerts, f"local chart alerts miss {sorted(REQUIRED_CHART_ALERTS - chart_alerts)}")
    check(len(chart_alerts) == 61, f"local chart has {len(chart_alerts)} product alerts, want 61 after four datasource-dependent rules are omitted")
    check(not KEPT & chart_alerts, f"platform alerts duplicated by the chart: {sorted(KEPT & chart_alerts)}")

if errors:
    print("\n".join("FAIL: " + e for e in errors))
    sys.exit(1)
print("agent dashboards and alerts come from the chart" + (" (local chart rendered)" if chart else ""))
