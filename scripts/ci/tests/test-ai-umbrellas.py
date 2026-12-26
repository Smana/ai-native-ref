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
