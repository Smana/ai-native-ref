#!/usr/bin/env python3
# requires: python3 kustomize
"""The broker's real config agrees with the chart values it replaces (R3). The postRenderer deletes
the chart's room-broker-config, so the broker reads this repository's config.yaml, while the chart
renders its RBAC, Service, policies and run-controller from the HelmRelease's values. For every
cloud's render, the config must restate the values: runs (group, namespace, namePrefix), the run
issuer's mode and subPattern (the chart's pattern for those runs), roomTools.auth and the MCP
tracing endpoint. A drift
would leave the broker watching one run kind while the chart grants and admits another. The
run-controller's model gateway and aliases are agent-gateway/model-gateway's, and so is the planner's
clients route: each config's human.intake.plan names what broker.modelGateway derives."""
import pathlib
import subprocess
import sys

try:
    import yaml
except ImportError:
    print("PyYAML is not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts/ci"))
import room_broker_chart  # noqa: E402

checks = {}
plans = {}
run_aliases = {}
values_by_cloud = {}
for cloud in ("aws-0", "gcp-0"):
    try:
        docs = room_broker_chart.build(ROOT, f"infrastructure/{cloud}/room-broker")
    except room_broker_chart.Unavailable as e:
        print(f"SKIP: {e}")
        sys.exit(77)
    release = next(d for d in docs if d["kind"] == "HelmRelease" and d["metadata"]["name"] == "room-broker")
    cm = next(d for d in docs if d["kind"] == "ConfigMap" and d["metadata"]["name"].startswith("room-broker-config"))
    values, config = release["spec"]["values"], yaml.safe_load(cm["data"]["config.yaml"])
    runs, broker = values["runs"], values["broker"]
    plans[cloud] = ((config.get("human") or {}).get("intake") or {}).get("plan") or {}
    run_aliases[cloud] = values["runController"]["model"]["gateway"]["aliases"]
    values_by_cloud[cloud] = values
    pattern = f"^system:serviceaccount:{runs['namespace']}:{runs['namePrefix']}([a-z2-7]{{8}})$"
    issuers = config.get("runIssuers") or []
    checks[f"{cloud}: config runs is the values' runs"] = config.get("runs") == runs
    checks[f"{cloud}: one run issuer, in the values' mode"] = (
        len(issuers) == 1 and issuers[0].get("mode", "jwks") == broker["runIssuer"]["mode"])
    checks[f"{cloud}: its subPattern is the chart's for those runs"] = bool(issuers) and issuers[0].get("subPattern") == pattern
    checks[f"{cloud}: roomTools.auth is the values'"] = (
        (config.get("roomTools") or {}).get("auth", "key") == broker["roomTools"].get("auth", "key"))
    checks[f"{cloud}: the real config enables the values' MCP tracing"] = (
        (config.get("tracing") or {}).get("otlpEndpoint") == broker["tracing"]["otlpEndpoint"])
    checks[f"{cloud}: the run-controller runs maku.ogenki.io runs"] = (
        values["runController"]["enabled"] is True and runs["group"] == "maku.ogenki.io")

# The runs call agent-gateway/model-gateway: the run-controller's gateway and aliases are that release's.
gw = yaml.safe_load((ROOT / "infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml").read_text())
gw_values = gw["spec"]["values"]
model = values["runController"]["model"]
checks["the runs call the model gateway release, by its name and namespace"] = (
    model["mode"] == "gateway" and model["gateway"]["service"] == gw_values["name"]
    and model["gateway"]["namespace"] == gw["metadata"]["namespace"])
# Per cloud: each cloud's gateway also serves the Gemini aliases (infrastructure/<cloud>/agent-gateway/model-gateway).
def gateway_aliases(cloud):
    out = subprocess.run(["kustomize", "build", str(ROOT / f"infrastructure/{cloud}/agent-gateway/model-gateway")],
                         capture_output=True, text=True, check=True).stdout
    hr = next(d for d in yaml.safe_load_all(out) if isinstance(d, dict) and d.get("kind") == "HelmRelease")
    return hr["spec"]["values"]["aliases"]


checks["each cloud's runs name exactly the aliases each listener of its gateway serves"] = all(
    sorted(run_aliases[cloud][c]) == sorted(gateway_aliases(cloud)[c])
    for cloud in run_aliases for c in ("public", "internal"))
# The vision aliases (harness screenshots, v5 Q16): each one an alias its listener serves, on every
# cloud, or the run-controller refuses its config at load.
run_vision = {cloud: values_by_cloud[cloud]["runController"]["model"]["gateway"].get("vision") or {} for cloud in run_aliases}
checks["each cloud's vision aliases are aliases its runs name"] = all(
    set(run_vision[cloud].get(c) or []) <= set(run_aliases[cloud][c])
    for cloud in run_vision for c in ("public", "internal"))
checks["it admits exactly these runs"] = (
    gw_values["runs"] == {"namespace": runs["namespace"], "namePrefix": runs["namePrefix"]})

# The planner calls the same release's clients listener (follow-up 3). config.yaml replaces the chart's
# config, so each copy states the URL and token the chart derives from broker.modelGateway itself.
mg = values["broker"].get("modelGateway") or {}
checks["broker.modelGateway names the model gateway release, its clients port and audience prefix"] = (
    mg.get("service") == gw_values["name"] and mg.get("namespace") == gw["metadata"]["namespace"]
    and mg.get("port") == (gw_values.get("listeners") or {}).get("clients", 8082)
    and mg.get("audiencePrefix") == gw_values.get("audiencePrefix", "maku-gateway"))
checks["the gateway admits this broker and serves its planner"] = (
    gw_values["broker"]["serviceAccount"] == "room-broker" and gw_values["broker"]["namespace"] == "agent-system"
    and gw_values["clients"]["planner"]["enabled"] is True)
for cloud, plan in plans.items():
    checks[f"{cloud}: human.intake.plan names the chart's planner route and token"] = (
        plan.get("url") == f"http://{mg.get('service')}.{mg.get('namespace')}.svc.cluster.local:{mg.get('port')}/clients/planner/v1"
        and plan.get("apiKeyFile") == "/var/run/secrets/maku/model-gateway/planner")

fails = 0
for desc, ok in checks.items():
    print(f"  {'ok  ' if ok else 'FAIL'} {desc}")
    fails += not ok
sys.exit(1 if fails else 0)
