#!/usr/bin/env bash
# requires: helm python3
# The chart owns the alert; this platform checks that its live classes are within the rendered selector.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
chart="${AGENT_FACTORY_CHART:-}"
python3 -c 'import yaml' 2>/dev/null || { echo "SKIP: pyyaml not installed"; exit 77; }
ROOT="$ROOT" CHART="$chart" python3 - <<'PY'
import os, re, subprocess, sys, tempfile, yaml
root, chart = os.environ["ROOT"], os.environ["CHART"]
sys.path.insert(0, os.path.join(root, "scripts/ci"))
import factory_config
live = set()
for repo in factory_config.config(root)["repositories"]:
    if repo["name"] == "Smana/cloud-native-ref":
        live = {n for n, c in repo["classes"].items() if not (c or {}).get("shadow") and ((c or {}).get("live") or (c or {}).get("monitor"))}
values_doc = next(d for d in yaml.safe_load_all(open(os.path.join(root, "tooling/base/agent-factory/helm-values-configmap.yaml")))
                  if d and d.get("kind") == "ConfigMap")
if chart:
    chart_args = [chart]
else:
    source = yaml.safe_load(open(os.path.join(root, "flux/sources/ocirepo-agent-factory.yaml")))
    chart_args = [source["spec"]["url"], "--version", source["spec"]["ref"]["tag"]]
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump(yaml.safe_load(values_doc["data"]["values.yaml"]), f)
    f.flush()
    rendered = subprocess.run(["helm", "template", "agent-factory", *chart_args, "-n", "agent-system", "-f", f.name],
                              check=True, text=True, capture_output=True).stdout
rules = [r for d in yaml.safe_load_all(rendered) if d and d.get("kind") == "PrometheusRule"
         for g in d["spec"]["groups"] for r in g["rules"] if r.get("alert") == "AgentFactoryClassPausedLong"]
if len(rules) != 1:
    sys.exit(f"want one chart AgentFactoryClassPausedLong, got {len(rules)}")
expr = rules[0]["expr"]
m = re.search(r'class=~"([^"]+)"', expr)
if m:
    covered = set(m.group(1).split("|"))
    if not live <= covered:
        sys.exit(f"live classes not covered: {sorted(live - covered)}")
elif 'class!=""' not in expr:
    sys.exit(f"chart alert neither covers every named class nor a live-class regex: {expr}")
print(f"PASS: chart alert covers {len(live)} live classes")
PY
