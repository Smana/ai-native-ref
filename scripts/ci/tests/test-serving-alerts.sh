#!/usr/bin/env bash
# requires: promtool python3
# A stopped model raises nothing; an on-demand GPU node does after an hour.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"; tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ROOT="$ROOT" OUT="$tmp" python3 - <<'PY'
import os, pathlib, yaml
llm = pathlib.Path(os.environ["ROOT"]) / "apps/base/ai/llm"
groups = []
for f in ("vmrule-ai-fleet.yaml", "vmrule-llm-slo.yaml"):
    for doc in yaml.safe_load_all((llm / f).read_text()):
        groups += doc["spec"]["groups"] if doc else []
for g in groups:
    for r in g["rules"]:
        r.pop("annotations", None)
names = [r.get("alert") for g in groups for r in g["rules"]]
for gone in ("LLMReplicaScaleDownToZero", "LLMPlatformSemanticRouterDown", "PromptfooStale"):
    assert gone not in names, f"{gone} is still here"
(pathlib.Path(os.environ["OUT"]) / "rules.yaml").write_text(yaml.safe_dump({"groups": groups}, sort_keys=False))
PY
cat >"$tmp/tests.yaml" <<'EOF_TESTS'
rule_files: [rules.yaml]
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - {series: 'karpenter_nodes_allocatable{nodepool="gpu-l4", capacity_type="on-demand", node_name="a", instance_type="g6.xlarge", resource_type="cpu"}', values: '4x90'}
      - {series: 'karpenter_nodes_allocatable{nodepool="gpu-l4", capacity_type="on-demand", node_name="a", instance_type="g6.xlarge", resource_type="memory"}', values: '9x90'}
    alert_rule_test:
      - {eval_time: 50m, alertname: LLMGpuNodeOnDemand, exp_alerts: []}
      - eval_time: 80m
        alertname: LLMGpuNodeOnDemand
        exp_alerts: [{exp_labels: {severity: warning, component: ai, instance_type: g6.xlarge}}]
  - interval: 1m
    input_series:
      - {series: 'karpenter_nodes_allocatable{nodepool="gpu-l4", capacity_type="spot", node_name="a", instance_type="g6.xlarge", resource_type="cpu"}', values: '4x90'}
      - {series: 'kube_deployment_status_replicas_available{namespace="llm", deployment="xplane-gemma-4-26b"}', values: '0x90'}
      - {series: 'kube_deployment_spec_replicas{namespace="llm", deployment="xplane-gemma-4-26b"}', values: '0x90'}
    alert_rule_test:
      - {eval_time: 80m, alertname: LLMGpuNodeOnDemand, exp_alerts: []}
      - {eval_time: 80m, alertname: LLMQueueDepthSustained, exp_alerts: []}
EOF_TESTS
cd "$tmp" && promtool test rules tests.yaml
