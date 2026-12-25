# Serving platform, clients and demo: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Steps marked **OWNER** bill money or change a live cluster: an agent prepares them and stops.

**Goal:** One claim, one GPU node and one model on each cloud, with a page that takes a person from a resumed platform to a useful answer in OpenCode.

**Architecture:** This plan wires together what plans 1 to 3 deliver. The default claim serves Gemma 4 26B from a signed weights image and is the same on both clouds. Candidate models and the optional Mistral 5 Nano session run in a separate "model lab": a Kubernetes Job with a two-hour deadline, outside the platform.

**Tech Stack:** Flux, Kustomize, Karpenter, vLLM v0.35.0, OpenCode v2, OpenWebUI v0.14.3, promptfoo 0.123.0, promtool, Bash, Python 3 with PyYAML, Hugo.

**Spec:** [serving platform, clients and demo](../specs/2026-12-25-serving-platform-demo-design.md) · **Overview:** [self-hosted serving](../specs/2026-12-25-self-hosted-serving-overview.md)

## Global Constraints

- **ANR** = `Smana/ai-native-ref`, **CNREF** = `Smana/cloud-native-ref`. Work in a git worktree from a freshly fetched `origin/main`, run `mise trust` in it, and rebase before every push. Never override `HOME`.
- **Needs first:** InferenceService v0.10.0 (plan 1), the signed Gemma image (plan 2, Task 6) and `ai-gateway` on agentgateway (plan 3, release B). Bump `crossplane-configuration` to `v0.10.0` in CNREF *first* (safe because `llm-platform` is `suspend: true` and the host holds no `InferenceService` claims), then bump `HOST_REF` in ANR Task 1 before running `task check` on `gemma-4-26b.yaml`. Before Task 6 resumes `aws-0`, plan 2 Task 8 (`models-pvc.yaml`, `s3-bucket.yaml`, `hf-token-externalsecret.yaml` removed) and plan 3 Task 10 (`apps/base/ai/llm/ai-gateway-routes/` removed) must also have landed so Flux does not reconcile deleted Qwen routes or missing EFS handles.
- **Evidence:** `task check` exits 0. One suite alone: `task host-profile && (cd .composite && <suite>)`.
- **Default model:** `RedHatAI/gemma-4-26B-A4B-it-NVFP4` at `3915921bd348e2f4007df67d52eda3fc942f4bc9`.
- **GPU:** one L4, spot first. No agent creates, resumes or destroys a cluster, or starts a GPU.
- **Site pages** follow `docs/docs-style.md`: no cluster names, no dates, measured figures only.
- **Commits:** conventional, in English, no trailers. The owner merges, tags and releases.

## File map

| File | Responsibility | Task |
|---|---|---|
| `apps/base/ai/llm/gemma-4-26b.yaml` | The default claim | 1 |
| `infrastructure/base/karpenter-nodepools-gpu/*.yaml` | One GPU node on the cluster's Kubernetes version | 1 |
| `apps/base/openwebui/app.yaml` | Closed sign-up, new version | 1 |
| `tooling/base/promptfoo/*.yaml` | Acceptance suite, started by hand | 1, 2 |
| `scripts/ci/tests/test-serving-platform.py` | Holds all of the above | 1 |
| `apps/base/ai/llm/{vmrule-*,grafana-dashboard}.yaml` | Alerts, state, cold start, GPU hours | 3 |
| `examples/serving/demo/` | The demo repository, four tasks, the bake-off runner | 4 |
| `scripts/ops/wake-model.sh` | Start a stopped model and wait | 4 |
| `scripts/ops/k8s/model-lab/` | Throwaway runs of candidate models | 5 |
| `website/content/docs/serving/`, decision records | Documentation | 7 |

## Order

```mermaid
flowchart LR
  T1["1 claim, node, clients"] --> T3["3 alerts"] --> T6["6 aws-0 session (owner)"]
  T1 --> T2["2 acceptance suite"] --> T6
  T4["4 demo tasks, wake script"] --> T5["5 model lab"] --> T6
  T6 --> T7["7 docs"] --> T8["8 gcp-0 session (owner)"]
  T6 --> T9["9 optional: Mistral 5 Nano (owner)"]
```

---

### Task 1: the default claim, its node and OpenWebUI (ANR)

**Files:**
- Create: `apps/base/ai/llm/gemma-4-26b.yaml`
- Delete: `apps/base/ai/llm/{qwen3-8b,qwen-coder,qwen-coder-fim,llamaguard3-1b}.yaml`
- Modify: `HOST_REF`, `apps/base/ai/llm/kustomization.yaml`, `apps/gcp-0/llm/kustomization.yaml`, `clusters/gcp-0-llm-platform/apps-llm.yaml`, `infrastructure/base/karpenter-nodepools-gpu/{gpu-l4-ec2nc,gpu-l4-nodepool}.yaml`, `apps/base/openwebui/app.yaml`, `tooling/base/promptfoo/cronjob.yaml`
- Test: `scripts/ci/tests/test-serving-platform.py`

**Interfaces:**
- Consumes: `spec.model.image` and `engineArgs` (plan 1), `${model_registry}` and the image digest (plan 2).
- Produces: model name `xplane-gemma-4-26b`, used by every later task.

The old models do not become files here. Every field they used (adapters, canaries, autocomplete) is in the examples of `crossplane-configuration`, which its CI renders.

- [ ] **Step 1: write the failing test**

```python
#!/usr/bin/env python3
"""The serving layer: one default claim, the same on both clouds; one small GPU node; closed sign-up."""
import pathlib
import re
import subprocess
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[3]
failed = 0


def check(name, ok, detail=""):
    global failed
    failed += not ok
    print("ok   " if ok else "FAIL ", name, "" if ok else detail)


def build(path):
    out = subprocess.run(["kubectl", "kustomize", "--load-restrictor=LoadRestrictionsNone", str(ROOT / path)],
                         capture_output=True, text=True, check=True).stdout
    return [d for d in yaml.safe_load_all(out) if d]


def quantity(value):
    return int(value.removesuffix("Gi"))


claims = {c: [d for d in build(p) if d["kind"] == "InferenceService"]
          for c, p in (("aws", "apps/llm"), ("gcp", "apps/gcp-0/llm"))}
check("one default claim", [len(v) for v in claims.values()] == [1, 1], {c: len(v) for c, v in claims.items()})
check("the claim is the same on both clouds", claims["aws"] == claims["gcp"])
spec = claims["aws"][0]["spec"]
image = spec["model"].get("image", "")
check("weights from the platform's registry, by digest",
      bool(re.fullmatch(r"\$\{model_registry\}/[a-z0-9.-]+@sha256:[0-9a-f]{64}", image)) and "0" * 64 not in image, image)
check("coding clients can call tools", bool(spec["model"].get("toolCallParser")))
# A g6.xlarge and a g2-standard-4 have 16 GiB; the node keeps some for itself.
res = spec.get("resources", {})
check("the pod fits a 16 GiB node",
      quantity(res.get("requests", {}).get("memory", "99Gi")) <= 11 and quantity(res.get("limits", {}).get("memory", "99Gi")) <= 14, res)

gpu = {d["kind"]: d["spec"] for d in build("infrastructure/base/karpenter-nodepools-gpu")}
check("one GPU at most", gpu["NodePool"]["limits"]["nvidia.com/gpu"] == "1")
want = re.search(r'variable "kubernetes_version".*?default\s*=\s*"([\d.]+)"',
                 (ROOT / "opentofu/aws/eks/init/variables.tf").read_text(), re.S).group(1)
ami = gpu["EC2NodeClass"]["amiSelectorTerms"][0]["ssmParameter"]
check("the GPU node image follows the cluster version", f"aws-k8s-{want}-nvidia" in ami, f"{ami}, cluster {want}")

app = next(d for d in build("apps/base/openwebui") if d["kind"] == "App")["spec"]
env = {e["name"]: e.get("value") for e in app["env"]}
for name, value in {"DEFAULT_USER_ROLE": "pending", "ENABLE_SIGNUP": "false", "ENABLE_PASSWORD_AUTH": "false",  # pragma: allowlist secret
                    "ENABLE_LOGIN_FORM": "false", "ENABLE_PERSISTENT_CONFIG": "false"}.items():
    check(f"OpenWebUI {name}={value}", env.get(name) == value, env.get(name))
check("OpenWebUI uses the default claim", env.get("DEFAULT_MODELS") == claims["aws"][0]["metadata"]["name"])

cron = next(d for d in build("tooling/base/promptfoo") if d["kind"] == "CronJob")["spec"]
check("the evaluation does not start a GPU every night", cron.get("suspend") is True)
sys.exit(failed)
```

- [ ] **Step 2: run it**

Run: `task host-profile && (cd .composite && python3 scripts/ci/tests/test-serving-platform.py)`
Expected: 14 `FAIL` lines, the first `one default claim {'aws': 4, 'gcp': 1}`.

- [ ] **Step 3: write the claim**

```yaml
---
# The platform's default model. Stopped until the first request; see scripts/ops/wake-model.sh.
apiVersion: cloud.ogenki.io/v1alpha1
kind: InferenceService
metadata:
  name: xplane-gemma-4-26b
  namespace: llm
spec:
  model:
    # models/gemma-4-26b-a4b.yaml, published by .github/workflows/model-weights.yaml
    image: ${model_registry}/gemma-4-26b-a4b@sha256:0000000000000000000000000000000000000000000000000000000000000000
    contextWindow: 65536
    maxNumSeqs: 4
    toolCallParser: gemma4
    reasoningParser: gemma4
  engineArgs:
    - --language-model-only
    - --chat-template=/vllm-workspace/examples/tool_chat_template_gemma4.jinja
    - '--default-chat-template-kwargs={"enable_thinking": true}'
  gateway:
    enabled: true
  # The composition's defaults do not fit a 16 GiB node. The weights are mapped files, so their
  # pages are reclaimable and do not need this much memory at once.
  resources:
    requests:
      cpu: "2"
      memory: 10Gi
    limits:
      cpu: "4"
      memory: 13Gi
```

Put the real digest in. It is the same in both registries:

```bash
tag=$(python3 scripts/models/weights_image.py tag models/gemma-4-26b-a4b.yaml)
digest=$(oras resolve "$(gh variable get AWS_MODEL_REGISTRY -R Smana/ai-native-ref)/gemma-4-26b-a4b:$tag")
sed -i "s/sha256:0\{64\}/$digest/" apps/base/ai/llm/gemma-4-26b.yaml
```

- [ ] **Step 4: remove the old claims**

```bash
git rm -q apps/base/ai/llm/{qwen3-8b,qwen-coder,qwen-coder-fim,llamaguard3-1b}.yaml
sed -i -e 's/  - qwen3-8b.yaml/  - gemma-4-26b.yaml/' -e '/  - \(qwen-coder\|qwen-coder-fim\|llamaguard3-1b\).yaml/d' apps/base/ai/llm/kustomization.yaml
sed -i '/^patches:/,$d' apps/gcp-0/llm/kustomization.yaml
```

- [ ] **Step 5: the GPU node and stale cluster comments**

```bash
sed -i -e 's/aws-k8s-1\.35-nvidia/aws-k8s-1.37-nvidia/' -e 's/Pinned to EKS 1\.35/Follows the cluster version/' infrastructure/base/karpenter-nodepools-gpu/gpu-l4-ec2nc.yaml
sed -i 's/nvidia.com\/gpu: "4"/nvidia.com\/gpu: "1"/' infrastructure/base/karpenter-nodepools-gpu/gpu-l4-nodepool.yaml
```

Also clean the stale 4-model / always-warm FIM comments in `infrastructure/base/karpenter-nodepools-gpu/gpu-l4-nodepool.yaml` and the stale 4-model / preload / "no KEDA on gcp-0" comments in `clusters/gcp-0-llm-platform/apps-llm.yaml`.

If plan 2's gate printed `pull mode parallel`, also copy the `userData` block of its `weights-gate-parallel` node class into `gpu-l4-ec2nc.yaml`, under `spec`. If it printed `default`, change nothing. On GCP the ComputeClass stays as it is: image streaming with image volumes is not documented, so the plan does not turn it on.

- [ ] **Step 6: OpenWebUI.** In `apps/base/openwebui/app.yaml`, set the tag, `DEFAULT_MODELS: xplane-gemma-4-26b`, and replace the `ENABLE_SIGNUP` and `DEFAULT_USER_ROLE` entries with the block below. Keep `ENABLE_OAUTH_SIGNUP: "true"`: it is how ZITADEL users get an account.

```yaml
    tag: "v0.14.3@sha256:49abb55aed2a250949a39c37078a997b8ab3df6a4dee1affc3e52f706349d076"
```

```yaml
    # Settings come from this file only. Otherwise the values saved in the database at first start
    # win, and the old "every new user is an admin" would survive this change.
    - name: ENABLE_PERSISTENT_CONFIG
      value: "false"
    - name: ENABLE_PASSWORD_AUTH  # pragma: allowlist secret
      value: "false"
    - name: ENABLE_LOGIN_FORM
      value: "false"
    - name: ENABLE_SIGNUP
      value: "false"

    # First user (whether local signup or first OIDC login) becomes
    # admin. Subsequent users default to `pending` and need an admin
    # to promote them from the OpenWebUI settings panel. Tighten via
    # Zitadel role/group claim mapping later if needed.
    - name: DEFAULT_USER_ROLE
      value: "pending"
```

The upgrade migrates the database, and v0.13.0 and v0.14.0 both ask for a backup first. Task 6 takes it. Existing users keep their role, so the owner demotes the ones that should not be admins.

- [ ] **Step 7: promptfoo stops running at night.** In `tooling/base/promptfoo/cronjob.yaml`, add above `schedule`:

```yaml
  # Manual only (started by hand after a model or engine change): a nightly run would start a GPU
  # every night. Wake the model first (scripts/ops/wake-model.sh) before creating a Job from this CronJob.
  suspend: true
```

- [ ] **Step 8: bump `HOST_REF`, test and commit**

Ensure CNREF has already bumped `crossplane-configuration` to `v0.10.0` (safe while `llm-platform` is `suspend: true` and the host has no `InferenceService` claims), and bump `HOST_REF` to that CNREF commit before running `task check` so `validate-manifests.sh` validates `gemma-4-26b.yaml` against the v0.10.0 XRD schema.

Run: `task check`
Expected: exit 0; the new suite prints 14 `ok` lines.

```bash
git add -A && git commit -m "feat(llm)!: serve one default model, Gemma 4 26B, on one GPU"
```

---

### Task 2: the acceptance suite (ANR)

**Files:**
- Modify: `tooling/base/promptfoo/eval-suite-configmap.yaml`, `tooling/base/promptfoo/cronjob.yaml`

**Interfaces:**
- Produces: metric `promptfoo_test_pass_rate{category}` for `tool_call`, `tool_loop`, `structured`, `edit`, `long_input`.

- [ ] **Step 1: replace the suite.** `data.promptfooconfig.yaml` becomes:

```yaml
description: "Acceptance of a model or engine for coding clients"

prompts: ["{{messages}}"]

providers:
  - id: openai:chat:xplane-gemma-4-26b
    config:
      apiBaseUrl: http://ai-gateway.ai-gateway.svc.cluster.local:8080/v1
      temperature: 0
      max_tokens: 4096

tests:
  - description: "one tool call, with the right argument"
    metadata: { category: tool_call }
    vars:
      messages: "Show me the content of src/main.py. Use a tool."
    options: &tools
      tools:
        - type: function
          function:
            name: read_file
            description: Read one file.
            parameters: { type: object, properties: { path: { type: string } }, required: [path], additionalProperties: false }
        - type: function
          function:
            name: edit_file
            description: Replace a text that occurs once in a file.
            parameters:
              type: object
              properties: { path: { type: string }, old: { type: string }, new: { type: string } }
              required: [path, old, new]
              additionalProperties: false
    assert:
      - type: javascript
        value: "const c = [].concat(output.tool_calls || output); c[0].type === 'function' && c.length === 1 && c[0].function.name === 'read_file' && JSON.parse(c[0].function.arguments).path === 'src/main.py'"

  - description: "second step of a loop: edit after reading"
    metadata: { category: tool_loop }
    vars:
      messages: |
        [{"role": "user", "content": "In src/limits.py, change MAX_ITEMS from 10 to 25."},
         {"role": "assistant", "content": null, "tool_calls": [{"id": "call00001", "type": "function", "function": {"name": "read_file", "arguments": "{\"path\": \"src/limits.py\"}"}}]},
         {"role": "tool", "tool_call_id": "call00001", "content": "MIN_ITEMS = 1\nMAX_ITEMS = 10\n"}]
    options: *tools
    assert:
      - type: javascript
        value: "const c = [].concat(output.tool_calls || output)[0].function; const a = JSON.parse(c.arguments); c.name === 'edit_file' && a.path === 'src/limits.py' && 'MIN_ITEMS = 1\\nMAX_ITEMS = 10\\n'.replace(a.old, a.new) === 'MIN_ITEMS = 1\\nMAX_ITEMS = 25\\n'"

  - description: "an issue as JSON that follows a schema"
    metadata: { category: structured }
    vars:
      messages: "Classify this issue. 'Since 2.4.0 the export button crashes the app on Windows. It worked in 2.3.1.'"
    options:
      response_format:
        type: json_schema
        json_schema:
          name: issue
          strict: true
          schema: &issue
            type: object
            properties:
              kind: { type: string, enum: [bug, feature, question] }
              platform: { type: string, enum: [linux, macos, windows, unknown] }
              version: { type: string }
              regression: { type: boolean }
            required: [kind, platform, version, regression]
            additionalProperties: false
    assert:
      - type: is-json
        value: *issue
      - type: javascript
        value: "const o = typeof output === 'string' ? JSON.parse(output) : output; o.kind === 'bug' && o.platform === 'windows' && o.version === '2.4.0' && o.regression === true"

  - description: "a small edit, nothing else changed"
    metadata: { category: edit }
    vars:
      messages: |
        Fix the off-by-one error. Answer with the whole function only: no explanation, no code fence.

        def last(items):
            return items[len(items)]
    assert:
      - type: regex
        value: '^\s*def last\(items\):\n\s+return items\[(len\(items\) ?- ?1|-1)\]\s*$'

  - description: "one fact in a 60 kB log"
    metadata: { category: long_input }
    vars:
      messages: file:///work/long-input.txt
    assert:
      - type: icontains
        value: "node-7f3a"
```

- [ ] **Step 2: generate the long input.** In `cronjob.yaml`, after `cp /suite/promptfooconfig.yaml …` (escape every `$i` as `$${i}` so Flux `postBuild` `envsubst` does not strip it to an empty string):

```sh
{ echo "Which node lost its disk? Answer with its name only."; i=0
  while [ $${i} -lt 1400 ]; do i=$((i + 1))
    [ $${i} = 640 ] && echo "line $${i} kernel: node-7f3a: disk nvme1n1 removed" || echo "line $${i} kubelet: node-$((i % 90 + 100)): probe succeeded"
  done; } > /work/long-input.txt
```

- [ ] **Step 3: try it without a GPU.** Save this stub as `/tmp/stub.py`. With an argument it answers badly on purpose.

```python
import http.server,json,sys
bad=len(sys.argv)>1
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(s):
        b=json.loads(s.rfile.read(int(s.headers['content-length']))); m=b['messages']; t=str(m[-1].get('content'))
        print(len(m),bool(b.get('tools')),(b.get('response_format') or {}).get('type'),len(t),flush=True)
        def tc(n,a): return {'role':'assistant','content':None,'tool_calls':[{'id':'c1','type':'function','function':{'name':n,'arguments':json.dumps(a)}}]}
        if m[-1]['role']=='tool': r=tc('edit_file',{'path':'src/limits.py','old':'MAX_ITEMS = 10','new':'MAX_ITEMS = 25'})
        elif b.get('tools'): r=tc('read_file',{'path':'src/main.py'})
        elif b.get('response_format'): r={'role':'assistant','content':json.dumps({'kind':'bug','platform':'windows','version':'2.4.0','regression':True})}
        elif 'off-by-one' in t: r={'role':'assistant','content':'def last(items):\n    return items[-1]'}
        else: r={'role':'assistant','content':'node-7f3a'}
        if bad: r={'role':'assistant','content':'sorry'}
        o=json.dumps({'id':'x','object':'chat.completion','model':'m','choices':[{'index':0,'finish_reason':'stop','message':r}],'usage':{'prompt_tokens':1,'completion_tokens':1,'total_tokens':2}}).encode()
        s.send_response(200); s.send_header('content-type','application/json'); s.end_headers(); s.wfile.write(o)
    def log_message(s,*a): pass
http.server.HTTPServer(('0.0.0.0',18099 if not bad else 18098),H).serve_forever()
```

```bash
mkdir -p /tmp/pf && yq '.data["promptfooconfig.yaml"]' tooling/base/promptfoo/eval-suite-configmap.yaml |
  sed 's#http://ai-gateway.ai-gateway.svc.cluster.local:8080#http://127.0.0.1:18099#' > /tmp/pf/promptfooconfig.yaml
cat > /tmp/pf/gen.sh <<'G'
{ echo "Which node lost its disk? Answer with its name only."; i=0
  while [ $i -lt 1400 ]; do i=$((i + 1))
    [ $i = 640 ] && echo "line $i kernel: node-7f3a: disk nvme1n1 removed" || echo "line $i kubelet: node-$((i % 90 + 100)): probe succeeded"
  done; } > /work/long-input.txt
G
python3 -I /tmp/stub.py & stub=$!
docker run --rm --network host -v /tmp/pf:/suite:ro --tmpfs /work:uid=10001 -u 10001 -e HOME=/work -e OPENAI_API_KEY=x \
  --entrypoint sh ghcr.io/promptfoo/promptfoo:0.123.0@sha256:e53a3332eee970854cfee19040e88ad9f72161c604d7262c477431af71555afd \
  -c 'cd /work && sh /suite/gen.sh && cp /suite/promptfooconfig.yaml . && promptfoo eval --no-progress-bar'
kill $stub
```

Expected: 5 passed. Run it again with `python3 -I /tmp/stub.py bad` and port 18098: 5 failed.

- [ ] **Step 4: commit**

Run: `task check`. Expected: exit 0.

```bash
git add tooling/base/promptfoo && git commit -m "feat(promptfoo): test what coding clients need from a model"
```

---

### Task 3: alerts and dashboard (ANR)

**Files:**
- Modify: `apps/base/ai/llm/{vmrule-ai-fleet,vmrule-llm-slo,grafana-dashboard}.yaml`
- Test: `scripts/ci/tests/test-serving-alerts.sh`

**Interfaces:**
- Consumes: `InferenceServiceNotStarting` (plan 1, fires after 20 minutes) and `HostedModelSpendHigh` (plan 3). Neither is repeated here.

- [ ] **Step 1: write the failing test**

```bash
#!/usr/bin/env bash
# requires: promtool python3
# A stopped model raises nothing; an on-demand GPU node does after an hour.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"; tmp="$(mktemp -d)"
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
```

Run: `bash scripts/ci/tests/test-serving-alerts.sh`
Expected: `AssertionError: LLMReplicaScaleDownToZero is still here`.

- [ ] **Step 2: change the rules**
  - `vmrule-llm-slo.yaml`: delete the alert `LLMReplicaScaleDownToZero` (zero replicas is now the normal state); update `LLMQueueDepthSustained` to drop the stale `runningRatioThreshold`/`cacheUtilizationThreshold` wording (lines 31–32); update Plan 3's comment referencing `LLMReplicaScaleDownToZero` to point to `InferenceServiceNotStarting`.
  - `vmrule-ai-fleet.yaml`: delete `LLMPlatformSemanticRouterDown` and `PromptfooStale`, and in `PromptfooRegression` fix the two sentences saying "nightly" and "Semantic Router" plus replace the broken `dashboard` link (`/d/llm-routing`, line 69) with `/d/ai-overview`. Put this where the router's alert was:

```yaml
        - alert: LLMGpuNodeOnDemand
          # AWS only: the GKE class buys spot or nothing. On-demand costs about nine times the spot price.
          expr: |
            count by (instance_type) (
              count by (node_name, instance_type) (karpenter_nodes_allocatable{nodepool="gpu-l4", capacity_type="on-demand"})
            ) > 0
          for: 1h
          labels:
            severity: warning
            component: ai
          annotations:
            summary: "The GPU node has been on-demand for an hour ({{ $labels.instance_type }})"
            description: |
              No spot capacity was found when the model started. Stop the model and start it again to
              ask for spot, or keep it and accept the price.
```

- [ ] **Step 3: update and add panels** in `grafana-dashboard.yaml`.
  - Update three existing panels:
    - Panel 2 (`Active models`): remove the red threshold at 0 replicas (0 is the normal stopped state).
    - Panel 22 (`Generation tokens/s by model`): drop `"L4 typically delivers ~20-25 tok/s for an 8B fp16 model."` from its description.
    - Panel 31 (`TTFT p95`): replace `"Cold-start spikes indicate KEDA wake-up."` — cold starts fail fast with HTTP 503 while KEDA wakes the model rather than producing a TTFT spike.
  - Add three panels after the row "Fleet at a glance" and move the rows below down by 4. Use `[14d:5m]` to match `vmsingle`'s 14-day retention (or `$__range`), with `or vector(0)` so an idle cluster shows `0` instead of No Data:

```json
{ "id": 6, "type": "stat", "title": "Time spent starting (last hour)",
  "description": "Seconds during which a pod was wanted but not ready: one cold start, if there was one.",
  "datasource": { "type": "prometheus", "uid": "$${datasource}" }, "gridPos": { "h": 4, "w": 8, "x": 0, "y": 5 },
  "targets": [{ "refId": "A", "legendFormat": "{{deployment}}", "expr": "sum_over_time(((kube_deployment_spec_replicas{namespace=\"llm\",deployment=~\"xplane-.*\"} - on (deployment) group_left () kube_deployment_status_replicas_available{namespace=\"llm\",deployment=~\"xplane-.*\"}) > bool 0)[1h:30s]) * 30" }],
  "fieldConfig": { "defaults": { "unit": "s" } } },
{ "id": 7, "type": "stat", "title": "GPU hours (14 days)",
  "datasource": { "type": "prometheus", "uid": "$${datasource}" }, "gridPos": { "h": 4, "w": 8, "x": 8, "y": 5 },
  "targets": [{ "refId": "A", "expr": "(sum_over_time(sum(kube_node_status_allocatable{resource=\"nvidia_com_gpu\"})[14d:5m]) / 12) or vector(0)" }],
  "fieldConfig": { "defaults": { "unit": "h", "decimals": 1 } } },
{ "id": 8, "type": "stat", "title": "GPU cost (14 days, estimate)",
  "description": "GPU hours at the AWS L4 (g6.xlarge) on-demand price in eu-west-3 ($1.02/h): an AWS upper bound (spot was about nine times cheaper in December 2026; GCP L4 pricing differs).",
  "datasource": { "type": "prometheus", "uid": "$${datasource}" }, "gridPos": { "h": 4, "w": 8, "x": 16, "y": 5 },
  "targets": [{ "refId": "A", "expr": "(sum_over_time(sum(kube_node_status_allocatable{resource=\"nvidia_com_gpu\"})[14d:5m]) / 12 * 1.02) or vector(0)" }],
  "fieldConfig": { "defaults": { "unit": "currencyUSD", "decimals": 2 } } }
```

- [ ] **Step 4: test and commit**

Run: `bash scripts/ci/tests/test-serving-alerts.sh && task check`
Expected: `SUCCESS`, then exit 0.

```bash
git add -A && git commit -m "feat(observability): show cold starts and GPU hours, stop alerting on a stopped model"
```

---

### Task 4: the demo tasks and the wake script (ANR)

**Files:**
- Create: `examples/serving/demo/{tasks.sh,bakeoff.sh,repo/}`, `scripts/ops/wake-model.sh`
- Modify: `scripts/ci/host-profile.sh`
- Test: `scripts/ci/tests/test-serving-demo-tasks.sh`, `scripts/ci/tests/test-wake-model.py`

**Interfaces:**
- Produces: `tasks.sh new|check <1-4> <directory>`; `MODEL_URL=… bakeoff.sh <model>`; `MODEL_KEY=… wake-model.sh <base URL> <model>`.

OpenCode v2.6.7 retries a 503 ten times over about 84 seconds, then gives up (`packages/core/src/model-retry.ts`). A cold start is expected to take longer, so the demo wakes the model first.

- [ ] **Step 1: write the failing tests**

`scripts/ci/tests/test-serving-demo-tasks.sh`:

```bash
#!/usr/bin/env bash
# Every demo task fails before its fix and passes after it.
set -uo pipefail
T="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)/examples/serving/demo/tasks.sh"
tmp="$(mktemp -d)"; rc=0
fix() {
  case $1 in
    1) sed -i 's/quantity > BULK_FROM/quantity >= BULK_FROM/' shop/pricing.py ;;
    2) sed -i -e 's/    args = parser/    parser.add_argument("--currency", default="EUR")\n    args = parser/' \
         -e 's/ \/ 100:.2f}")/ \/ 100:.2f} {args.currency}")/' shop/cli.py ;;
    3) grep -rl line_total --include='*.py' . | xargs sed -i 's/line_total/price_line/g' ;;
    4) sed -i 's/"database_pool": 40/"database_pool": 20/' config/shop.json ;;
  esac
}
for n in 1 2 3 4; do
  "$T" new "$n" "$tmp/$n" >/dev/null || { echo "FAIL  task $n: new"; rc=1; continue; }
  if "$T" check "$n" "$tmp/$n" >/dev/null 2>&1; then echo "FAIL  task $n passes before any work"; rc=1; fi
  (cd "$tmp/$n" && fix "$n")
  if "$T" check "$n" "$tmp/$n" >/dev/null 2>&1; then echo "ok    task $n"; else echo "FAIL  task $n: its fix is refused"; rc=1; fi
done
exit $rc
```

`scripts/ci/tests/test-wake-model.py`:

```python
#!/usr/bin/env python3
"""wake-model.sh: retries a 503 until the model answers, stops at once on a bad key."""
import http.server
import os
import pathlib
import subprocess
import sys
import threading

SCRIPT = pathlib.Path(__file__).resolve().parents[3] / "scripts/ops/wake-model.sh"
answers, seen = [], []


class Gateway(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["content-length"]))
        seen.append((self.path, self.headers.get("authorization")))
        self.send_response(answers.pop(0) if len(answers) > 1 else answers[0])
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Gateway)
threading.Thread(target=server.serve_forever, daemon=True).start()
failed = 0


def check(name, codes, want_rc, want_calls, limit="30", suffix="/v1"):
    global failed
    answers[:], seen[:] = codes, []
    r = subprocess.run([str(SCRIPT), f"http://127.0.0.1:{server.server_port}{suffix}", "m"], capture_output=True, text=True,
                       env={**os.environ, "MODEL_KEY": "k", "WAKE_INTERVAL_SECONDS": "0", "WAKE_TIMEOUT_SECONDS": limit})
    good = r.returncode == want_rc and len(seen) == want_calls and set(seen) == {("/v1/chat/completions", "Bearer k")}
    failed += not good
    print("ok   " if good else "FAIL ", name, "" if good else (r.returncode, seen, r.stderr))


check("a 503 is retried until 200", [503, 503, 200], 0, 3, suffix="/v1/")
check("a bad key stops at once", [401], 1, 1)
check("a bad request stops at once", [400], 1, 1)
check("a rate limit stops at once", [429], 1, 1)
check("it gives up at the limit", [503], 1, 1, limit="0")
sys.exit(failed)
```

Run both. Expected: four `FAIL  task <n>: new`, then a `FileNotFoundError` for `wake-model.sh`.

- [ ] **Step 2: the repository.** `repo/shop/__init__.py` and `repo/tests/__init__.py` are empty; `repo/.gitignore` holds `__pycache__/`.

`repo/shop/pricing.py`:

```python
"""Prices are integers, in cents."""

BULK_FROM = 10
BULK_PERCENT = 15


def line_total(unit_price, quantity):
    """Price of one order line, with the bulk discount from BULK_FROM items."""
    total = unit_price * quantity
    if quantity > BULK_FROM:
        total -= total * BULK_PERCENT // 100
    return total
```

`repo/shop/cart.py`:

```python
from shop.pricing import line_total


def cart_total(lines):
    """lines: a list of (name, unit price in cents, quantity)."""
    return sum(line_total(price, quantity) for _, price, quantity in lines)
```

`repo/shop/report.py`:

```python
from shop.pricing import line_total


def rows(lines):
    return [f"{name:<12}{quantity:>4}{line_total(price, quantity) / 100:>10.2f}"
            for name, price, quantity in lines]
```

`repo/shop/cli.py`:

```python
import argparse
import json

from shop.cart import cart_total
from shop.report import rows


def main(argv=None):
    parser = argparse.ArgumentParser(prog="shop")
    parser.add_argument("order", help="JSON file: a list of [name, cents, quantity]")
    args = parser.parse_args(argv)
    with open(args.order) as fh:
        lines = json.load(fh)
    print("\n".join(rows(lines)))
    print(f"TOTAL {cart_total(lines) / 100:.2f}")


if __name__ == "__main__":
    main()
```

`repo/tests/test_shop.py`:

```python
import unittest

from shop.cart import cart_total
from shop.pricing import line_total


class Pricing(unittest.TestCase):
    def test_no_discount_below_ten(self):
        self.assertEqual(line_total(200, 9), 1800)

    def test_discount_starts_at_ten(self):
        self.assertEqual(line_total(200, 10), 1700)

    def test_cart(self):
        self.assertEqual(cart_total([("pen", 200, 1), ("cup", 500, 2)]), 1200)


if __name__ == "__main__":
    unittest.main()
```

`repo/config/shop.json`:

```json
{"currency": "EUR", "listen": "0.0.0.0:8080", "workers": 4, "request_timeout_seconds": 30, "database_pool": 40, "database_max_connections": 20}
```

`repo/README.md`:

```markdown
# shop

Run the tests with `python3 -m unittest`. Print an order with `python3 -m shop.cli order.json`.
```

- [ ] **Step 3: the scripts**, then `chmod +x` the three of them.

`examples/serving/demo/tasks.sh`:

```bash
#!/usr/bin/env bash
# Small coding tasks on one small repository: task 1 is the demo, 1 to 4 the model bake-off.
#   tasks.sh new <1-4> <new directory>     a fresh copy of the repository; prints the prompt
#   tasks.sh check <1-4> <directory>       exit 0 if the task is done
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cmd=${1:?new or check}; n=${2:?task number}; dir=${3:?directory}

prompt() {
  case $n in
    1) echo "A test fails. Find the cause, fix the code and run the tests again. Do not change the tests." ;;
    2) echo "Add a --currency option to the command line, default EUR. The total line must end with the currency code, for example 'TOTAL 12.00 EUR'. Add a test for it and run all the tests." ;;
    3) echo "Rename the function line_total to price_line everywhere, tests included, and run the tests." ;;
    4) echo "The service fails at start. Read logs/app.log, find the cause and fix config/shop.json with the smallest change. Do not lower the pool below 20 connections." ;;
    *) echo "unknown task $n" >&2; exit 2 ;;
  esac
}

fix_pricing() { sed -i 's/quantity > BULK_FROM/quantity >= BULK_FROM/' shop/pricing.py; }

case $cmd in
  new)
    prompt >/dev/null
    [ ! -e "$dir" ] || { echo "$dir exists: give a new directory" >&2; exit 2; }
    cp -r "$here/repo" "$dir"; cd "$dir"
    [ "$n" = 1 ] || fix_pricing
    if [ "$n" = 4 ]; then
      mkdir logs
      for i in $(seq 1 300); do
        t=$(printf '2026-01-01T00:%02d:%02dZ' $((i / 60)) $((i % 60)))
        if [ "$i" = 187 ]; then
          echo "$t ERROR db: pool of 40 refused: server allows database_max_connections=20"
        elif [ "$i" -gt 187 ] && [ $((i % 9)) = 0 ]; then
          echo "$t ERROR http: worker $((i % 4)) not ready: no database connection"
        else echo "$t INFO http: probe $i ok"; fi
      done > logs/app.log
    fi
    git init -q -b main && git add -A
    git -c user.name=demo -c user.email=demo@example.invalid commit -qm "start"
    prompt ;;
  check)
    cd "$dir"
    [ "$n" = 4 ] || python3 -m unittest -q
    case $n in
      1) git diff --quiet HEAD -- tests || { echo "the tests were changed"; exit 1; } ;;
      2) echo '[["pen", 200, 1]]' > .order.json
         python3 -m shop.cli .order.json | grep -qx 'TOTAL 2.00 EUR'
         python3 -m shop.cli --currency USD .order.json | grep -qx 'TOTAL 2.00 USD' ;;
      3) if grep -rn line_total --include='*.py' .; then echo "the old name is left"; exit 1; fi
         grep -rq 'def price_line' shop ;;
      4) python3 - <<'P'
import json
c = json.load(open("config/shop.json"))
assert c["database_pool"] == 20 and c["database_max_connections"] == 20, c
assert (c["currency"], c["listen"], c["workers"], c["request_timeout_seconds"]) == ("EUR", "0.0.0.0:8080", 4, 30), c
P
      ;;
      *) echo "unknown task $n" >&2; exit 2 ;;
    esac
    echo "task $n: done" ;;
  *) echo "new or check" >&2; exit 2 ;;
esac
```

`examples/serving/demo/bakeoff.sh`:

```bash
#!/usr/bin/env bash
# Runs tasks 1 to 4 three times each with OpenCode against one model and prints the score.
#   MODEL_URL=http://127.0.0.1:8000/v1 bakeoff.sh <served model name>
# OpenCode runs commands without asking (--auto). Run it in a container or on a machine you can lose.
set -uo pipefail
model=${1:?served model name}; url=${MODEL_URL:?}; runs=${RUNS:-3}
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$(mktemp -d)"; pass=0; total=0
for n in 1 2 3 4; do
  for r in $(seq "$runs"); do
    d="$out/task$n-run$r"; prompt=$("$here/tasks.sh" new "$n" "$d") || exit 2
    jq -n --arg u "$url" --arg m "$model" '{"$schema": "https://opencode.ai/config.json",
      provider: {lab: {npm: "@ai-sdk/openai-compatible", name: "lab",
        options: {baseURL: $u, apiKey: "{env:MODEL_KEY}"},
        models: {($m): {name: $m, limit: {context: 65536, output: 8192}}}}}}' > "$d/opencode.json"
    echo opencode.json >> "$d/.git/info/exclude"
    start=$(date +%s)
    (cd "$d" && MODEL_KEY="${MODEL_KEY:-none}" timeout 600 "${OPENCODE:-opencode}" run --standalone --auto \
      --format json -m "lab/$model" "$prompt" </dev/null >"$out/task$n-run$r.jsonl" 2>"$out/task$n-run$r.err")
    code=$?; took=$(($(date +%s) - start)); total=$((total + 1)); result=FAIL
    if [ $code = 0 ] && "$here/tasks.sh" check "$n" "$d" >/dev/null 2>&1; then result=pass; pass=$((pass + 1)); fi
    printf '%-6s task %s run %s %4ss exit %s\n' "$result" "$n" "$r" "$took" "$code"
  done
done
echo "$model: $pass/$total. Transcripts: $out"
```

`scripts/ops/wake-model.sh`:

```bash
#!/usr/bin/env bash
# Starts a stopped model: sends one small request, then waits until the model answers.
#   MODEL_KEY=<your key> wake-model.sh <base URL ending in /v1> <model>
set -euo pipefail
url=${1:?base URL}; url=${url%/}; model=${2:?model}; : "${MODEL_KEY:?your personal key}"
limit=${WAKE_TIMEOUT_SECONDS:-1200}; start=$(date +%s)
body=$(printf '{"model":"%s","max_tokens":1,"messages":[{"role":"user","content":"ping"}]}' "$model")
while :; do
  # The key goes through stdin, so it is not in the process list.
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$MODEL_KEY" |
    curl -s -o /dev/null -w '%{http_code}' --max-time 60 -K - -H 'content-type: application/json' -d "$body" "$url/chat/completions") || code=000
  took=$(($(date +%s) - start))
  case $code in
    200) echo "$model answered after ${took}s"; exit 0 ;;
    400 | 401 | 403 | 404 | 429) echo "HTTP $code: request rejected (check the URL, key, model name or rate limit)" >&2; exit 1 ;;
  esac
  [ "$took" -lt "$limit" ] || { echo "$model did not answer within ${limit}s (last HTTP $code)" >&2; exit 1; }
  echo "${took}s: HTTP $code, waiting"; sleep "${WAKE_INTERVAL_SECONDS:-10}"
done
```

Also add `examples` to both directory lists (`for d in ...` and `git ls-files -z -- ...`) in `scripts/ci/host-profile.sh` so `test-serving-demo-tasks.sh` finds `examples/serving/demo/tasks.sh` inside `.composite/` during `task check`.

- [ ] **Step 4: run the tests and commit**

Expected: four `ok    task <n>` lines and five `ok` lines. Then `task check` exits 0.

```bash
git add -A && git commit -m "feat(serving): add the demo tasks, a bake-off runner and a wake script"
```

---

### Task 5: the model lab (ANR)

**Files:**
- Create: `scripts/ops/k8s/model-lab/{lab.sh,gpu-h100.yaml}`
- Test: `scripts/ci/tests/test-model-lab.py`

**Interfaces:**
- Produces: `lab.sh render|start|stop <gemma|muse|devstral|nano>`; each model answers under its short name on port 8000.

A claim cannot run these candidates: the composition fixes the vLLM image and refuses `--load-format`, and Muse and Mistral 5 Nano need other images. The lab downloads weights from Hugging Face at a fixed commit, in its own namespace. Nothing the platform serves uses it.

- [ ] **Step 1: write the failing test**

```python
#!/usr/bin/env python3
"""The model lab: every model is pinned, stops by itself, and nothing deploys it through Flux."""
import pathlib
import re
import subprocess
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[3]
LAB = ROOT / "scripts/ops/k8s/model-lab"
failed = 0


def check(name, ok):
    global failed
    failed += not ok
    print("ok   " if ok else "FAIL ", name)


for model in ("gemma", "muse", "devstral", "nano"):
    text = subprocess.run([str(LAB / "lab.sh"), "render", model], capture_output=True, text=True, check=True).stdout
    job = next(d for d in yaml.safe_load_all(text) if d["kind"] == "Job")
    pod = job["spec"]["template"]["spec"]
    c = pod["containers"][0]
    check(f"{model}: image pinned by digest", bool(re.search(r"@sha256:[0-9a-f]{64}$", c["image"])))
    check(f"{model}: weights pinned by commit", any(re.fullmatch(r"--revision=[0-9a-f]{40}", a) for a in c["args"]))
    check(f"{model}: stops within two hours", job["spec"]["activeDeadlineSeconds"] <= 7200)
    check(f"{model}: every argument is a string", all(isinstance(a, str) for a in c["args"]))
    check(f"{model}: no cluster token", pod["automountServiceAccountToken"] is False)
pool = yaml.safe_load((LAB / "gpu-h100.yaml").read_text())["spec"]
check("h100: one GPU at most", pool["limits"]["nvidia.com/gpu"] == "1")
check("h100: the node expires", pool["template"]["spec"]["expireAfter"] == "3h")
sys.exit(failed)
```

Run: `python3 scripts/ci/tests/test-model-lab.py`
Expected: `FileNotFoundError` for `lab.sh`.

- [ ] **Step 2: write the script**, then `chmod +x` it.

```bash
#!/usr/bin/env bash
# Runs one candidate model for at most two hours, outside the platform: no gateway, no claim, no key.
# For comparisons and one-off demos on AWS. The Job's deadline stops the model; Karpenter then removes the node.
#   lab.sh render <gemma|muse|devstral|nano>    print the manifests
#   lab.sh start  <model>                       apply them and wait for the model
#   lab.sh stop   <model>                       stop it now
# Then: kubectl -n model-lab port-forward job/<model> 8000:8000
set -euo pipefail
cmd=${1:?render, start or stop}; m=${2:?model}
stable=vllm/vllm-openai:v0.35.0@sha256:626d4b152473e627bf5e90e91e4e37a654e9e3701c27926e89acec55a6cc3c56
pool=gpu-l4; mem=10Gi; memlimit=13Gi
case $m in
  gemma) image=$stable; repo=RedHatAI/gemma-4-26B-A4B-it-NVFP4
    rev=3915921bd348e2f4007df67d52eda3fc942f4bc9 # pragma: allowlist secret
    args=(--language-model-only --max-model-len=65536 --max-num-seqs=4 --enable-auto-tool-choice
      --tool-call-parser=gemma4 --reasoning-parser=gemma4
      --chat-template=/vllm-workspace/examples/tool_chat_template_gemma4.jinja
      '--default-chat-template-kwargs={"enable_thinking": true}') ;;
  muse) image=vllm/vllm-openai@sha256:7c2f42c2f79cecbca77046bd57f0c61c43295b1d7d48cf63148d7b190f49940f # tag muse-glimmer-15
    repo=meta-models/Muse-Glimmer-1.5-30B-NVFP4
    rev=10be8b0abc62ea899ac715f7d9ad29517b203604 # pragma: allowlist secret
    # Before running, pin meta-models/Muse-Glimmer-1.5-30B-NVFP4-assistant's commit SHA in draft_revision.
    args=(--generation-config=auto --language-model-only --max-model-len=65536 --max-num-seqs=4
      --enable-auto-tool-choice --tool-call-parser=muse --reasoning-parser=muse
      '--speculative-config={"method":"dflash","model":"meta-models/Muse-Glimmer-1.5-30B-NVFP4-assistant","num_speculative_tokens":15}') ;;
  devstral) image=$stable; repo=cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit
    rev=bc5b177f48aca71d8600baf69aafc03f1822ec66 # pragma: allowlist secret
    args=(--language-model-only --tokenizer-mode=mistral --kv-cache-dtype=fp8 --max-model-len=40960
      --max-num-seqs=2 --enable-auto-tool-choice --tool-call-parser=mistral) ;;
  nano) image=vllm/vllm-openai@sha256:fe864df2ede66f8e2e750754a997e610721c567ca73dfc682524ee0fc660eca9 # nightly of 2026-12-25
    repo=mistralai/NemoChonk-Nano-95B-A7B-Preview
    rev=001e8a39c5a0559a4da5683056bcc5547f0a2a18 # pragma: allowlist secret
    pool=gpu-h100; mem=64Gi; memlimit=128Gi
    args=(--tokenizer-mode=mistral --config-format=mistral --load-format=mistral --max-model-len=131072
      --max-num-seqs=4 --enable-auto-tool-choice --tool-call-parser=mistral --reasoning-parser=mistral
      '--speculative-config={"method":"mtp","num_speculative_tokens":3}') ;;
  *) echo "unknown model $m" >&2; exit 2 ;;
esac

render() {
  cat <<Y
apiVersion: v1
kind: Namespace
metadata:
  name: model-lab
  labels: {pod-security.kubernetes.io/enforce: restricted}
---
# Out: DNS, and HTTPS to download the weights. In: kubelet readiness probe (and port-forward) from the node.
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: model-lab, namespace: model-lab}
spec:
  endpointSelector: {}
  ingress:
    - fromEntities: [host]
      toPorts: [{ports: [{port: "8000", protocol: TCP}]}]
  egress:
    - toEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: kube-system, k8s-app: kube-dns}}]
      toPorts: [{ports: [{port: "53", protocol: UDP}, {port: "53", protocol: TCP}]}]
    - toEntities: [world]
      toPorts: [{ports: [{port: "443", protocol: TCP}]}]
---
apiVersion: batch/v1
kind: Job
metadata: {name: $m, namespace: model-lab}
spec:
  activeDeadlineSeconds: 7200
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      runtimeClassName: nvidia
      nodeSelector: {karpenter.sh/nodepool: $pool}
      tolerations: [{key: nvidia.com/gpu, operator: Exists, effect: NoSchedule}]
      securityContext: {runAsNonRoot: true, runAsUser: 1001, fsGroup: 1001, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: vllm
          image: $image
          args:
            - --model=$repo
            - --revision=$rev
            - --served-model-name=$m
            - --gpu-memory-utilization=0.92
$(printf "            - '%s'\n" "${args[@]}")
          env: [{name: HOME, value: /cache}, {name: HF_HOME, value: /cache/hf}, {name: USER, value: vllm}]
          ports: [{containerPort: 8000, name: http}]
          readinessProbe: {httpGet: {path: /health, port: http}, periodSeconds: 5}
          resources:
            requests: {cpu: "2", memory: $mem, nvidia.com/gpu: "1"}
            limits: {memory: $memlimit, nvidia.com/gpu: "1"}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: cache, mountPath: /cache}, {name: tmp, mountPath: /tmp}, {name: shm, mountPath: /dev/shm}]
      volumes:
        - {name: cache, emptyDir: {}}
        - {name: tmp, emptyDir: {}}
        - {name: shm, emptyDir: {medium: Memory, sizeLimit: 2Gi}}
Y
}

case $cmd in
  render) render ;;
  start)
    kubectl -n model-lab delete "job/$m" --ignore-not-found --wait=true
    render | kubectl apply -f -
    deadline=$(($(date +%s) + 2700))
    while :; do
      ready=$(kubectl -n model-lab get "job/$m" -o jsonpath='{.status.ready}' 2>/dev/null || true)
      failed=$(kubectl -n model-lab get "job/$m" -o jsonpath='{.status.failed}' 2>/dev/null || true)
      [ "${ready:-0}" -ge 1 ] && break
      if [ "${failed:-0}" -ge 1 ]; then
        echo "job/$m failed; see: kubectl -n model-lab logs job/$m" >&2; exit 1
      fi
      [ "$(date +%s)" -lt "$deadline" ] || { echo "job/$m not ready after 45m" >&2; exit 1; }
      sleep 5
    done ;;
  stop) kubectl -n model-lab delete "job/$m" --ignore-not-found ;;
  *) echo "render, start or stop" >&2; exit 2 ;;
esac
```

- [ ] **Step 3: the H100 pool**

```yaml
# One H100 for the Mistral 5 Nano session. Applied by hand, in no Flux path. $8.94 an hour on-demand in eu-west-3.
apiVersion: karpenter.sh/v1
kind: NodePool
metadata: {name: gpu-h100}
spec:
  limits: {nvidia.com/gpu: "1"}
  disruption: {consolidationPolicy: WhenEmpty, consolidateAfter: 30s}
  template:
    spec:
      nodeClassRef: {group: karpenter.k8s.aws, kind: EC2NodeClass, name: gpu-l4}
      # The second stop: a node older than three hours is drained whatever runs on it.
      expireAfter: 3h
      terminationGracePeriod: 5m
      startupTaints: [{key: node.cilium.io/agent-not-ready, value: "true", effect: NoExecute}]
      taints: [{key: nvidia.com/gpu, value: "true", effect: NoSchedule}]
      requirements:
        - {key: node.kubernetes.io/instance-type, operator: In, values: [p5.4xlarge]}
        - {key: karpenter.sh/capacity-type, operator: In, values: [on-demand]}
```

- [ ] **Step 4: test and commit**

Run: `python3 scripts/ci/tests/test-model-lab.py && task check`
Expected: 22 `ok` lines, then exit 0.

```bash
git add -A && git commit -m "feat(serving): add a throwaway lab for candidate models"
```

---

### Task 6: OWNER. The aws-0 session

Record every output in `docs/runbooks/serving/results-aws-0-<date>.md`. The bake-off keeps one L4 for about two hours: about $2 on-demand. Stop at the first check that fails and fix it before going on.

- [ ] **Step 1: back up OpenWebUI chat data.** Take the SQLite backup *before* bumping the CNREF pin so Flux cannot roll out v0.14.3 and run migrations first:

```bash
kubectl -n apps exec deploy/xplane-openwebui -- python3 -c "import sqlite3; s=sqlite3.connect('/app/backend/data/webui.db'); d=sqlite3.connect('/tmp/webui.db'); s.backup(d)"   # only if it already runs
kubectl -n apps exec deploy/xplane-openwebui -- cat /tmp/webui.db > ~/webui-backup.db   # chat history: keep it out of Git
```

- [ ] **Step 2: pin `ai-native-ref` and resume `llm-platform`.** Confirm `crossplane-configuration` is already at `v0.10.0` in CNREF (bumped before Task 1) and that Plan 2 Task 8 (`models-pvc.yaml`, `s3-bucket.yaml`, `hf-token-externalsecret.yaml` removed) and Plan 3 Task 10 (`apps/base/ai/llm/ai-gateway-routes/` removed) are included in the ANR release so Flux does not reconcile deleted Qwen routes or missing EFS handles. Open a CNREF PR pinning `ai-native-ref` to the release with Tasks 1 to 5, merge it, then resume:

```bash
flux resume kustomization llm-platform -n flux-system
kubectl -n llm get inferenceservice,scaledobject,deploy,pod
```

Expected: the claim is `Ready`, `Serving` is `Stopped`, and no GPU node exists. A pod may appear for a few seconds.

- [ ] **Step 3: bake-off**, about 35 minutes a model. Hold the claim at zero first: the pool allows one GPU.

```bash
kubectl -n llm annotate --overwrite scaledobject/xplane-gemma-4-26b autoscaling.keda.sh/paused-replicas=0
for m in gemma muse devstral; do
  scripts/ops/k8s/model-lab/lab.sh start $m
  kubectl -n model-lab port-forward job/$m 8000:8000 >/dev/null & pf=$!; sleep 3
  MODEL_URL=http://127.0.0.1:8000/v1 examples/serving/demo/bakeoff.sh $m | tee -a bakeoff.txt
  kubectl -n model-lab logs job/$m | grep -E 'Avg generation throughput|GPU KV cache size' | tail -3 | tee -a bakeoff.txt
  kill $pf; scripts/ops/k8s/model-lab/lab.sh stop $m
done
kubectl -n llm annotate scaledobject/xplane-gemma-4-26b autoscaling.keda.sh/paused-replicas-
```

| Result | Decision |
|---|---|
| Gemma passes at least 10 of 12 and nobody beats it by 2 | Keep Gemma |
| Muse passes at least 2 more than Gemma, with no run ended by a tool-call error | Switch to Muse once a vLLM **release** loads its checkpoint; until then keep Gemma |
| Devstral passes at least 2 more than both | Switch to Devstral, with a 40,960-token context |
| Nobody reaches 10 of 12 | Stop and choose again: the demo would not hold |

If Muse does not start, add `--kv-cache-memory=1200000000`; if it still fails, remove `--speculative-config`.

- [ ] **Step 4: cold start, three times**

```bash
export MODEL_KEY=$(bao kv get -field=api_key platform/ai-gateway/clients/smana)
URL=https://llm.<private-domain>/v1
scripts/ops/wake-model.sh $URL xplane-gemma-4-26b
kubectl -n llm get events --sort-by=.lastTimestamp | grep -E 'Scheduled|Pulled|Started'
kubectl get node -l karpenter.sh/nodepool=gpu-l4 -L node.kubernetes.io/instance-type,karpenter.sh/capacity-type
```

Between two runs, annotate `paused-replicas=0`, wait until the node is gone, then remove the annotation. If the pod is `OOMKilled` while it loads, set the pool to `g6.2xlarge` and the memory limit to 26Gi, and record it.

- [ ] **Step 5: driver, admission and acceptance**
  - Plan 1, Task 10, step 3: read the GPU driver version.
  - Plan 2, Task 7, step 7: an unsigned weights image is refused.
  - `kubectl -n promptfoo create job accept-1 --from=cronjob/promptfoo`, then `kubectl -n promptfoo logs -f job/accept-1`. Expected: five categories at pass rate 1.

- [ ] **Step 6: the demo, five times.** Configure OpenCode as in the coding clients page.

```bash
for i in 1 2 3 4 5; do
  d=$(mktemp -d)/shop; prompt=$(examples/serving/demo/tasks.sh new 1 "$d")
  (cd "$d" && opencode run --auto -m ogenki/xplane-gemma-4-26b "$prompt"); examples/serving/demo/tasks.sh check 1 "$d"
done
```

Expected: `task 1: done` at least 4 times out of 5.

- [ ] **Step 7: stops and interruptions**
  - Send nothing for 35 minutes. Expected: no pod, and no GPU node (SC3).
  - Wake the model, then `kubectl drain <gpu node> --ignore-daemonsets --delete-emptydir-data`. Expected: a new node, and the model answers again.
  - Sign in to OpenWebUI with a new ZITADEL user. Expected: "Account activation pending" (SC5). Demote the existing users who should not be admins.

- [ ] **Step 8: commit the results** and suspend `llm-platform` again: `docs(runbooks): record the serving session on AWS`.

---

### Task 7: documentation and decision records (ANR)

**Files:**
- Create: `website/content/docs/serving/demo.md`, two decision records
- Modify: `website/content/docs/serving/{_index,ai-gateway,autoscaling-and-gpu,coding-clients,observability}.md`, `website/content/docs/reference/inference-service.md`, `website/content/docs/status.md`, `website/layouts/home.html`, `website/content/docs/decisions/_index.md`, records 0003, 0004, 0021 and 0050, `README.md`, `clusters/*-llm-platform/README.md`
- Delete: `docs/architecture/llm-platform.drawio` and `website/static/images/diagrams/llm-platform-{1,2,3}.svg` (also inspect `website/static/images/diagrams/ai-platform-2.svg` for stale components)

- [ ] **Step 1: find every stale sentence**

```bash
git grep -nIiE 'semantic router|MoM|envoy|S3 Files|FUSE|qwen|llama ?guard|endpoint picker|30.{0,4}90 s|HF_TOKEN|preload' -- website/content/docs website/layouts/home.html clusters README.md | grep -v /decisions/
```

Expected now: many lines. After step 3: none.

- [ ] **Step 2: write `demo.md`**

````markdown
---
title: "Demo: from a claim to a coding agent"
linkTitle: Demo
weight: 5
diataxis: tutorial
description: "Declare a model, watch the platform start a GPU for it, then use it from OpenCode."
---

You declare one model. The platform starts a GPU when somebody asks for it, and stops it when nobody does.

## Before you start

You need the serving layer resumed ([Model serving]({{< relref "/docs/serving/_index.md#turning-it-on" >}})), a personal key, and OpenCode configured as in [Coding clients]({{< relref "/docs/serving/coding-clients.md#opencode" >}}).

## 1. Look at the model that is not running

```bash
kubectl -n llm get inferenceservice,deployment,pod
```

The claim is ready and there is no pod. A stopped model costs nothing.

## 2. Wake it

```bash
export MODEL_KEY=<your key>
scripts/ops/wake-model.sh https://llm.<your-domain>/v1 xplane-gemma-4-26b
```

The first request gets an error at once and starts the model. In a second terminal, watch the GPU node and the model pod arrive separately (nodes do not carry the model label):

```bash
kubectl get nodes -l karpenter.sh/nodepool=gpu-l4 --watch            # on GCP: -l cloud.google.com/compute-class=gpu-l4
kubectl -n llm get pods -l app.kubernetes.io/name=xplane-gemma-4-26b --watch
```

## 3. Give it a task

```bash
prompt=$(examples/serving/demo/tasks.sh new 1 /tmp/shop)
cd /tmp/shop && opencode run --auto -m ogenki/xplane-gemma-4-26b "$prompt"
```

`--auto` runs edits and tests unattended in `/tmp/shop` (matching the Task 6 verification loop); omit it to approve each tool call interactively. The repository has one failing test. OpenCode reads the code, corrects it and runs the tests. Check the result from the platform's repository:

```bash
examples/serving/demo/tasks.sh check 1 /tmp/shop
```

## 4. Watch it stop

Thirty minutes after the last request the pod stops, and its node leaves shortly after. To stop it now:

```bash
kubectl -n llm annotate --overwrite scaledobject/xplane-gemma-4-26b autoscaling.keda.sh/paused-replicas=0
```

Remove the annotation to let requests start it again.
````

After step 2 of the page, add one sentence with the median and the worst cold start of Task 6.

- [ ] **Step 3: rewrite the five serving pages, site chrome, and the reference**

| Page | It must say |
|---|---|
| `_index.md` | The overview's first diagram; one model, one GPU, stopped by default; how to turn it on; limits: one model at a time, a cold start, no hosted fallback |
| `ai-gateway.md` | agentgateway; one key per person or tool; the order key, limit, model; hourly token limits per client, in memory, per replica; Chat Completions, Messages and Responses |
| `autoscaling-and-gpu.md` | What wakes and stops a model; the three `paused-replicas` commands of plan 1; measured cold start; one GPU, spot first; what an interruption does |
| `coding-clients.md` | OpenCode first, with the block below; Claude Code through `ANTHROPIC_AUTH_TOKEN`; "ask for your own key", never a shared one; OpenWebUI accounts wait for approval |
| `observability.md` | The new panels and alerts of plans 1, 3 and 4; the acceptance suite is manual (`suspend: true`) and requires waking the model first before creating a Job |
| `reference/inference-service.md` | The fields of `crossplane-configuration`'s `apis/inferenceservice/definition.yaml` at v0.10.0 |

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "ogenki": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Ogenki AI Gateway",
      "options": { "baseURL": "https://llm.<your-domain>/v1", "apiKey": "{env:MODEL_KEY}" },
      "models": {
        "xplane-gemma-4-26b": { "name": "Gemma 4 26B", "limit": { "context": 65536, "output": 8192 } },
        "tier-frontier": { "name": "Hosted frontier model" }
      }
    }
  }
}
```

Also update `website/layouts/home.html`, `website/content/docs/decisions/_index.md`, `README.md`, and `status.md`: in `status.md`, update `llm-platform` ("one model on a spot L4, stopped until the first request"), the `ai-gateway` row, the "Known serving gaps" row (keep only the limits listed above), and the Future Roadmap. Preserve existing heading anchors `#turning-it-on`, `#opencode`, `#known-gaps`, and `#gpu-sharing`, and keep exact ISO dates inside `docs/runbooks/serving/results-<cloud>-<date>.md` and front matter `lastVerified` (not site prose) so `check-reader-first.py` passes `task docs`.

- [ ] **Step 4: decision records.** Take the next two free numbers after checking both sequences:

```bash
git -C ../maku ls-tree -r --name-only origin/main | grep -oE 'decisions/[0-9]{4}' | sort | tail -1; ls website/content/docs/decisions | sort | tail -2
```

On 2026-12-25 they were 0066 and 0067. Each has the front matter and headings of `0057-ai-platform-own-repository.md`. Their content:

| Record | Decision | Because | Revisit when |
|---|---|---|---|
| One gateway technology for people and agents | `ai-gateway` runs on agentgateway, with its own gateway, keys and policies. Envoy Gateway, Agent Router and the Semantic Router go | Two stacks to patch, 16 advisories by version range, one unprotected pod in front of every request | agentgateway's API leaves alpha, or several models need automatic routing |
| Models stop when idle | A gateway metric wakes a model through KEDA; 30 minutes without traffic stops it; no hosted fallback | A GPU is paid only while used, and a silent fallback would send prompts to a provider the user did not choose | The measured cold start is not acceptable, or a gateway can hold a request |

In 0003, 0004 and 0021, set `**Status**: Superseded` with one sentence: 0003 by the plain vLLM Deployment under our own API, compared again in December 2026; 0004 and 0021 by signed weights images. In 0050, replace the sentence about `ai-gateway` with "`ai-gateway` now has hourly limits in its own proxy", linked to the first new record.

- [ ] **Step 5: check and commit**

Run the grep of step 1 again, then `task docs && task check`.
Expected: no line, then exit 0 twice (SC6).

```bash
git add -A && git commit -m "docs(serving): describe the one-model platform and its demo"
```

---

### Task 8: OWNER. The gcp-0 session

- [ ] Check the quota `GPUS_ALL_REGIONS` is at least 1, and ensure CNREF's `infrastructure/gcp-0/computeclass/gpu-l4.yaml` sets `spec.priorities[].storage.bootDiskSize: 120` (and verify `g2-standard-4` allocatable memory fits the claim's 10Gi request / 13Gi limit).
- [ ] Repeat Task 6 without step 1, step 3 (the lab is AWS only), or the OpenWebUI sign-in check in step 7 (OpenWebUI runs on AWS only). Use `cloud.google.com/compute-class=gpu-l4` instead of the Karpenter label for node commands, and read `gke-gcp-0-vars` (not `eks-aws-0-vars`) for the Kyverno admission check.
- [ ] Record the node's real taints, and correct the `UNVERIFIED` comment in CNREF's `infrastructure/gcp-0/computeclass/gpu-l4.yaml`.
- [ ] Commit `docs/runbooks/serving/results-gcp-0-<date>.md`, and add GCP's cold start to the demo page. Until then `status.md` says GCP is experimental.

---

### Task 9: OWNER, optional. One Mistral 5 Nano session

Only after Task 6 has passed. One H100 (`p5.4xlarge`) costs $8.94 an hour in eu-west-3, so a two-hour session is about $18. On 2026-12-25 the account's on-demand quota was enough. The licence is a modified MIT: a model-as-a-service business, or a company above $1B in revenue, needs an agreement with Mistral.

**Not verified:** that it fits an 80 GB H100 with a useful context. vLLM's own tests used an H200 and a B300; Mistral's model card names one H100.

- [ ] **Step 1: check the engine image still exists**

```bash
docker buildx imagetools inspect vllm/vllm-openai@sha256:fe864df2ede66f8e2e750754a997e610721c567ca73dfc682524ee0fc660eca9 >/dev/null && echo present
gh release list -R vllm-project/vllm -L 3
```

If a release newer than v0.36.0 contains `vllm/models/mistral/mistral5`, use its digest in `lab.sh`. If the nightly is gone and no release has it, take the newest `nightly-<commit>` tag.

- [ ] **Step 2: run it**, with `llm-platform` resumed, since the pool uses its node class

```bash
kubectl apply -f scripts/ops/k8s/model-lab/gpu-h100.yaml
scripts/ops/k8s/model-lab/lab.sh start nano      # downloads 63 GB, then loads
kubectl -n model-lab port-forward job/nano 8000:8000 >/dev/null & pf=$!
MODEL_URL=http://127.0.0.1:8000/v1 RUNS=1 examples/serving/demo/bakeoff.sh nano
```

If it runs out of memory, lower `--max-model-len` to 65536, then remove `--speculative-config`.

- [ ] **Step 3: stop it and check that the bill stops**

```bash
kill $pf; scripts/ops/k8s/model-lab/lab.sh stop nano
kubectl wait --for=delete node -l karpenter.sh/nodepool=gpu-h100 --timeout=10m
kubectl delete nodepool gpu-h100
```

Expected: the node is gone. If you forget, the Job ends after two hours and the node expires after three.

---

## Spec coverage

| Spec | Where |
|---|---|
| The model, bake-off | Tasks 1, 5, 6 |
| GPU nodes | Task 1; memory and spot in Task 6 |
| Claims and layers, SC4 | Task 1 |
| Clients, SC5 | Tasks 1, 2, 4; checked in Task 6 |
| Observability | Task 3, plans 1 and 3 |
| Documentation, decision records, SC6 | Task 7 |
| Demo, SC1, SC2, SC3 | Tasks 4, 6, 8 |
| Mistral 5 Nano | Tasks 5, 9 |

**Tested on 2026-12-25, in a scratch copy:** the platform, alert, demo task, wake script and model lab suites; the bake-off runner with a client that does nothing (0 of 4); the acceptance suite with the pinned promptfoo image against a good and a bad stub. **Not tested:** `task check` with these changes, the dashboard panels, any model on a GPU, OpenCode against vLLM, and the OpenWebUI upgrade on existing data.
