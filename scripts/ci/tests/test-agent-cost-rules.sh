#!/usr/bin/env bash
# requires: promtool python3
# Platform-owned cost alerts only. Product cost/cache rules are tested in Maku's chart.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
python3 -c 'import yaml' 2>/dev/null || { echo "SKIP: pyyaml not installed"; exit 77; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ROOT="$ROOT" OUT="$tmp" python3 - <<'PY' || exit 1
import os, yaml
root, out = os.environ["ROOT"], os.environ["OUT"]
def docs(rel):
    return [d for d in yaml.safe_load_all(open(os.path.join(root, rel))) if isinstance(d, dict)]
def alert(rel, group_name, name):
    found = [r for d in docs(rel) for g in d["spec"]["groups"] if g["name"] == group_name
             for r in g["rules"] if r.get("alert") == name]
    if len(found) != 1:
        raise SystemExit(f"{rel}: expected one {name}, got {len(found)}")
    found[0].pop("annotations", None)
    return found[0]
near = alert("observability/base/agent-platform/vmrule-platform.yaml", "agent-platform", "AnthropicFleetNearCap")
frontier = alert("infrastructure/base/llm-gateway/vmrule-llm-gateway.yaml", "llm-gateway-budgets", "FrontierSpendGuardTripped")
threshold = " > 13.6"
if not near["expr"].endswith(threshold):
    raise SystemExit("AnthropicFleetNearCap threshold changed")
fleet = {"record": "test:anthropic_fleet:usd24h", "expr": near["expr"][:-len(threshold)]}
yaml.safe_dump({"groups": [{"name": "platform-cost-alerts", "rules": [near, frontier, fleet]}]},
               open(os.path.join(out, "rules.yaml"), "w"), sort_keys=False)
PY
cat >"$tmp/tests.yaml" <<'EOF'
rule_files: [rules.yaml]
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - {series: 'agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model="claude-opus-5-5"}', values: '5x100'}
      - {series: 'agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model="glm-5.3"}', values: '20x100'}
    promql_expr_test:
      - {expr: test:anthropic_fleet:usd24h, eval_time: 90m, exp_samples: [{labels: 'test:anthropic_fleet:usd24h', value: 5}]}
    alert_rule_test:
      - {eval_time: 90m, alertname: AnthropicFleetNearCap, exp_alerts: []}
  - interval: 1m
    input_series:
      - {series: 'agentgateway_gen_ai_client_cost_usd_total{job="model-gateway", namespace="agent-gateway", gen_ai_request_model="claude-opus-5-5"}', values: '0 14x100'}
    promql_expr_test:
      - {expr: test:anthropic_fleet:usd24h, eval_time: 90m, exp_samples: [{labels: 'test:anthropic_fleet:usd24h', value: 14}]}
    alert_rule_test:
      - {eval_time: 5m, alertname: AnthropicFleetNearCap, exp_alerts: []}
      - eval_time: 90m
        alertname: AnthropicFleetNearCap
        exp_alerts: [{exp_labels: {severity: warning}}]
  - interval: 1m
    input_series:
      - {series: 'gen_ai_client_token_usage_sum{namespace="agent-gateway", gen_ai_original_model="claude-opus-5-5", gen_ai_token_type="input"}', values: '0+1000000x40'}
    alert_rule_test:
      - {eval_time: 30m, alertname: FrontierSpendGuardTripped, exp_alerts: []}
  - interval: 1m
    input_series:
      - {series: 'gen_ai_client_token_usage_sum{namespace="envoy-gateway-system", gen_ai_original_model="claude-opus-5-5", gen_ai_token_type="input"}', values: '0+1000000x40'}
    alert_rule_test:
      - eval_time: 30m
        alertname: FrontierSpendGuardTripped
        exp_alerts: [{exp_labels: {severity: warning, component: ai}}]
EOF
cd "$tmp" && promtool test rules tests.yaml
