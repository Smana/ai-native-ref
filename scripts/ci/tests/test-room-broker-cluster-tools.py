#!/usr/bin/env python3
# requires: python3 kustomize helm
"""Triager cluster tools agree with the gateway profile, identity and network policy."""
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
    checks[f"{cloud}: the {ROLE} alone, on the {CLASS} class alone"] = ct.get("roles") == [ROLE] and ct.get("classes") == [CLASS]
    checks[f"{cloud}: egress selects the gateway's pods on {port}"] = (
        ct.get("gateway") == {"namespace": gateway["metadata"]["namespace"], "podLabels": plane_labels, "port": port})
    checks[f"{cloud}: readOnlyTools is not empty and lists no tool twice"] = bool(tools) and len(tools) == len(set(tools))
    outside = sorted(set(tools) - granted)
    checks[f"{cloud}: every read-only tool is one profiles/{ROLE}.{CLASS}.yaml grants{': not ' + ', '.join(outside) if outside else ''}"] = not outside
    omitted = sorted(granted - set(tools) - REACHED_ELSEWHERE)
    checks[f"{cloud}: every profile tool is classed read-only or reached elsewhere{': missing ' + ', '.join(omitted) if omitted else ''}"] = not omitted
    config = next((d for d in rendered if d["kind"] == "ConfigMap" and "run-controller" in d["metadata"]["name"]
                   and any("clusterTools" in str(v) for v in (d.get("data") or {}).values())), None)
    checks[f"{cloud}: the pinned chart renders clusterTools into the run controller's config"] = config is not None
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
