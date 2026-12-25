#!/usr/bin/env bash
# requires: promtool python3
# ai-gateway's alerts, evaluated, and its queries: Maku's gateways emit the same
# agentgateway_* names, so a query with no namespace mixes the agents' traffic in.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
python3 -c 'import yaml' 2>/dev/null || { echo "SKIP: pyyaml not installed"; exit 77; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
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
