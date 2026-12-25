# InferenceService Fix, Slim and Scale to Zero: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the confirmed bugs in the InferenceService composition without changing its API (release 1a, v0.9.33), prove start-on-request on a local cluster, then ship the slim API that takes weights from an image and scales from zero (release 1b, v0.10.0).

**Architecture:** One KCL module, `apis/inferenceservice/kcl/main.k`, is inlined into two Compositions by `task generate`. 1a edits it in place. 1b replaces it with a 374-line module that renders a vLLM Deployment with read-only image volumes, a KEDA ScaledObject driven by a gateway counter and by vLLM's own load, and `agentgateway.dev` objects.

**Tech Stack:** Crossplane 2 (function-kcl v0.13.3), KCL 0.11.3, KEDA 2.21.2, agentgateway v1.8.1, VictoriaMetrics, vLLM v0.35.0, k3d.

**Spec:** [InferenceService: fix, slim, scale to zero](../specs/2026-12-25-inferenceservice-slim-design.md)

## Global Constraints

- **Repository:** `Smana/crossplane-configuration`, in a git worktree branched from a freshly fetched `origin/main`. Run `mise trust` in it first. Never run a command with `HOME` overridden. Line numbers below are those of `e11ea8e`.
- **Pull request #75** (`fix/env-dedupe-gpu-quantity`) touches the same files and conflicts with `main` today: part of it already landed through #74. It will be rebased and merged first. It makes the GPU quantity a string; if it is closed instead, 1b brings that change anyway, and Task 11 must also drop `GPU_QUANTITY` from `scripts/validate_render.py`. After it merges, line numbers shift by a few lines and the goldens are regenerated, never merged by hand.
- **Generated files:** never edit `composition-*.yaml` or `tests/golden/*` by hand. Use `task generate` and `python3 scripts/render_check.py --write` (added in Task 1), then read the diff.
- **`kcl test` is not enough.** The local KCL does not reproduce what function-kcl does to string literals. Only `task render` shows it.
- **Evidence:** `task check` exits 0, with docker running.
- **Order:** nothing in 1b is merged before Task 6 prints `PASS`. Merging and tagging `v0.10.0` (1b) also waits on Plan 2 Task 1's live `g6.xlarge` cold-pull benchmark passing (within 60 s of S3 streaming), since failure reverts the weights API to bucket streaming.
- **Commits:** conventional, in English, no trailers.
- **Owner steps:** merging, tagging and releasing are marked **Owner**. Deleting the k3d cluster is too.

## File map

| File | Release | Change |
|---|---|---|
| `functions.yaml` | 1a | The host's three versions |
| `scripts/check_function_pins.py`, `taskfile.yaml`, `.github/workflows/ci.yaml` | 1a | New drift check |
| `scripts/render_check.py` | 1a | `--write` |
| `apis/inferenceservice/kcl/main.k` | 1a, 1b | Edited, then replaced |
| `apis/inferenceservice/kcl/{main_test.k,settings-example.yaml,README.md}` | 1a, 1b | Tests added, then all replaced |
| `apis/inferenceservice/definition.yaml` | 1a, 1b | Two rules, then a new `spec` |
| `tests/scale-to-zero/` | proof, 1b | New |
| `examples/inferenceservice-*.yaml`, `tests/golden/inferenceservice-*.yaml` | 1a, 1b | Regenerated; `endpointpicker` deleted in 1b |
| `scripts/{assemble.sh,capture_golden.py,render_check.py}`, `tests/crds/aigateway.envoyproxy.io_aiservicebackends.yaml`, `packages/{aws,gcp}/crossplane.yaml`, `README.md` | 1b | References to removed things |

---

# Release 1a: bug fixes, v0.9.33

### Task 1: test with the functions the host runs

**Files:**
- Modify: `functions.yaml`, `scripts/render_check.py:99`, `taskfile.yaml:26-31`, `.github/workflows/ci.yaml:12-17,60`
- Create: `scripts/check_function_pins.py`

**Interfaces:**
- Produces: `task function-pins`, and `render_check.py --write`, which every later task uses to update goldens.

- [ ] **Step 1: write the check**

```python
#!/usr/bin/env python3
"""Fail when functions.yaml differs from the functions the host cluster runs.

A function release can change what a module renders: function-kcl v0.12.3 broke the
preload command while this repository still tested v0.12.2.

Usage: check_function_pins.py [path-or-url of the host's functions.yaml]
"""
import pathlib
import sys
import urllib.request

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
HOST = ("https://raw.githubusercontent.com/Smana/cloud-native-ref/main/"
        "infrastructure/base/crossplane/functions/functions.yaml")


def pins(text: str) -> dict[str, str]:
    return {d["metadata"]["name"]: d["spec"]["package"]
            for d in yaml.safe_load_all(text) if d and d.get("kind") == "Function"}


def main() -> int:
    source = sys.argv[1] if len(sys.argv) > 1 else HOST
    if source.startswith("https://"):
        with urllib.request.urlopen(source, timeout=30) as response:
            host = pins(response.read().decode())
    else:
        host = pins(pathlib.Path(source).read_text())
    ours = pins((ROOT / "functions.yaml").read_text())
    drift = sorted(n for n in ours.keys() | host.keys() if ours.get(n) != host.get(n))
    for name in drift:
        print(f"DRIFT {name}: here {ours.get(name)}, host {host.get(name)}", file=sys.stderr)
    if not drift:
        print(f"{len(ours)} function pins match the host")
    return 1 if drift else 0


if __name__ == "__main__":
    sys.exit(main())
```

- [ ] **Step 2: see it fail on today's pins**

Run: `python3 scripts/check_function_pins.py; echo "rc=$?"`
Expected: three `DRIFT` lines (auto-ready v0.7.0 and v0.7.5, environment-configs v0.8.0 and v0.9.3, kcl v0.12.2 and v0.13.3), then `rc=1`.

- [ ] **Step 3: pin the host's versions**

```bash
sed -i 's#function-environment-configs:v0.8.0#function-environment-configs:v0.9.3#
s#function-kcl:v0.12.2#function-kcl:v0.13.3#
s#function-auto-ready:v0.7.0#function-auto-ready:v0.7.5#' functions.yaml
python3 scripts/check_function_pins.py
```

Expected: `3 function pins match the host`.

- [ ] **Step 4: run it in `task check` and CI**

In `taskfile.yaml`, add `- task: function-pins` as the first command of `check`, and this task after `check`:

```yaml
  function-pins:
    desc: Fail if functions.yaml differs from the functions the host runs
    cmds:
      - python3 scripts/check_function_pins.py
```

In `.github/workflows/ci.yaml`, delete the comment lines about "Task 7" and "Task 8" with the paragraph that introduces them, and add before `Render equivalence against golden fixtures`:

```yaml
      # Fetches the host's functions.yaml over HTTPS.
      - name: Function versions match the host
        run: task function-pins
```

- [ ] **Step 5: let `render_check.py` update goldens**

In `main()`, just before `want = (GOLDEN / example.name).read_text()`:

```python
        # Review the diff before committing: --write accepts whatever was rendered.
        if "--write" in sys.argv[1:]:
            (GOLDEN / example.name).write_text(proc.stdout)
```

- [ ] **Step 6: see the download bug appear**

Run: `task render`
Expected: `22/26 match`, exit 1. Each of the four InferenceService examples differs by one line:

```diff
-            hf download Qwen/Qwen3-8B --revision main --local-dir "$DIR" --max-workers 1
+            hf download Qwen/Qwen3-8B--revision main --local-dir "$DIR" --max-workers 1
```

Do not use `--write` here. This is the failing test of Task 2.

- [ ] **Step 7: commit**

```bash
git add functions.yaml scripts taskfile.yaml .github/workflows/ci.yaml
git commit -m "test: render with the function versions the host runs"
```

### Task 2: repair the download command

**Files:** Modify `apis/inferenceservice/kcl/main.k:1213-1250`

function-kcl v0.12.3 and later drop all whitespace that starts a literal placed after a `+`, **newlines included**. Moving only the `hf download` line into its own variable is not enough: the line after it then loses its newline and joins it. The script becomes one literal with placeholders.

- [ ] **Step 1: replace the concatenations.** Put this comment above `_preloadCommand`, then change four places in the script. The lines between them stay.

```python
    # One literal with placeholders, no concatenation: function-kcl v0.12.3 and later
    # drop the whitespace, newlines included, that starts a literal after a `+`.
```

| Line | New text |
|---|---|
| 1214 | `DIR="/models/__REVISION__"` |
| 1216 | `WANT="__REPOSITORY__@__REVISION__"` |
| 1247 | `  hf download __REPOSITORY__ --revision __REVISION__ --local-dir "$DIR" --max-workers 1` |
| 1249 | `fi__LORA_DOWNLOADS__echo '[preload] Done.'` |

Line 1250, the closing `"""`, becomes:

```python
""".replace("__REPOSITORY__", _modelRepository).replace("__REVISION__", _modelRevision).replace("__LORA_DOWNLOADS__", _loraDownloadSnippet)
```

- [ ] **Step 2: verify**

Run: `task generate && task render`
Expected: `26/26 match`. The goldens did not change, so the rendered script is the one that worked before.

- [ ] **Step 3: commit**

```bash
git add apis/inferenceservice
git commit -m "fix(inferenceservice): keep the space in the weights download command"
```

### Task 3: zero replicas, KV offload and quantization

**Files:**
- Modify: `apis/inferenceservice/kcl/main.k:57-70,82,164,167,526-536`, `main_test.k:102,683-684`, `README.md:42,45,117,446`, `apis/inferenceservice/definition.yaml:70,257`

**Interfaces:**
- Produces: `_default(value, fallback)`, kept in 1b.

- [ ] **Step 1: write the tests.** Append to `main_test.k`:

```python
# ---- Test: a claim's zero is kept, an unset field gets the default ----
test_default_keeps_zero = lambda {
    assert _default(0, 1) == 0, "zero is a value, not an unset field"
    assert _default(Undefined, 1) == 1, "an unset field takes the default"
    assert _default(None, 1) == 1, "a null field takes the default"
}

# ---- Test: KV offload moves the KV cache, not the weights ----
test_kv_offload_flag = lambda {
    _args = [r for r in items if r.kind == "Deployment"][0].spec.template.spec.containers[0].args
    assert "--cpu-offload-gb" not in _args, "--cpu-offload-gb offloads the model weights"
    _i = [i for i in range(len(_args)) if _args[i] == "--kv-offloading-size"]
    assert len(_i) == 1 and _args[_i[0] + 1] == "16", "expected --kv-offloading-size 16"
}

# ---- Test: a claim's fp8 renders the name vLLM still supports ----
test_quantization_fp8 = lambda {
    _args = [r for r in items if r.kind == "Deployment"][0].spec.template.spec.containers[0].args
    _i = [i for i in range(len(_args)) if _args[i] == "--quantization"]
    assert _args[_i[0] + 1] == "fp8_per_tensor", "fp8 is deprecated in vLLM"
}
```

The fixture claims `minReplicas: 0`, but line 102 repeats the bug it should catch. Compare with the claim:

```python
    assert so.spec.minReplicaCount == _oxr.spec.scaling.minReplicas, "minReplicaCount mismatch"
```

The test that compares the refused flags with the XRD (line 683) never ran: its path does not exist in this repository. Set `_xrdPath = "../definition.yaml"` on line 684, and add `"--kv-offloading-size", "--kv-offloading-backend"` to `_reservedEngineFlags`.

- [ ] **Step 2: see them fail**

Run: `cd apis/inferenceservice/kcl && kcl test . -Y settings-example.yaml`
Expected: a compile error, `name '_default' is not defined`. With only the helper of Step 3 added, `test_scaledobject_prometheus_triggers`, `test_kv_offload_flag`, `test_quantization_fp8` and `test_engine_args_denylist_lockstep` print `FAIL`.

- [ ] **Step 3: fix the defaults.** Above line 57:

```python
# A default applies only when the field is unset. `or` also replaces 0.
_default = lambda value: any, fallback: any -> any {
    fallback if value in [None, Undefined] else value
}
```

Then every numeric `X or Y` on lines 62 to 70, 164, 167 and 526 to 536 becomes `_default(X, Y)`:

```bash
python3 - <<'PY'
import pathlib, re
p = pathlib.Path("apis/inferenceservice/kcl/main.k")
p.write_text(re.sub(
    r'(oxr\.spec\.(?:scaling|healthProbes)\?\.[A-Za-z?.]+|oxr\.spec\.model\?\.maxNumSeqs|oxr\.spec\.gpu\.count'
    r'|oxr\.spec\.model\.contextWindow|oxr\.spec\.cache\?\.kvOffload\?\.sizeGB) or ("[0-9.]+"|[0-9]+|_DEFAULTS\.\w+)',
    r'_default(\1, \2)', p.read_text()))
PY
grep -cE '_default\(oxr' apis/inferenceservice/kcl/main.k
```

Expected: `19`.

- [ ] **Step 4: fix the two flags**

```python
# vLLM deprecated `fp8` for the explicit `fp8_per_tensor`; the claim keeps `fp8`.
_modelQuantization = {fp8 = "fp8_per_tensor"}[oxr.spec.model.quantization] or oxr.spec.model.quantization or "fp16"
```

```python
_kvOffloadArgs = ["--kv-offloading-size", str(_default(oxr.spec.cache?.kvOffload?.sizeGB, 16))] if oxr.spec.cache?.kvOffload?.enabled else []
```

In `definition.yaml`, replace the message on line 70 and add two rules after it:

```yaml
                  message: "--cpu-offload-gb offloads the model weights, not the KV cache; use spec.cache.kvOffload.{enabled,sizeGB}"
                - rule: '!has(self.engineArgs) || self.engineArgs.all(a, a != "--kv-offloading-size" && !a.startsWith("--kv-offloading-size="))'
                  message: "--kv-offloading-size is composition-managed; use spec.cache.kvOffload.{enabled,sizeGB}"
                - rule: '!has(self.engineArgs) || self.engineArgs.all(a, a != "--kv-offloading-backend" && !a.startsWith("--kv-offloading-backend="))'
                  message: "--kv-offloading-backend is composition-managed; use spec.cache.kvOffload.{enabled,sizeGB}"
```

- [ ] **Step 5: warn about zero replicas.** Until now a claim's `0` silently became 1. In 1a it is honoured, but every trigger reads vLLM's own metrics, so nothing starts a stopped model again; 1b adds the wake-up. In `definition.yaml`, append to the description of `scaling.minReplicas`:

```yaml
                        0 stops the model when it is idle. Every trigger
                        reads vLLM's own metrics, so nothing starts it
                        again: scale the Deployment to 1 by hand.
```

In `apis/inferenceservice/kcl/README.md`, lines 42 and 446 promise that the client only has to retry. Replace both with: `0 is allowed, but nothing starts the model again: scale it by hand.` On lines 45 and 117, replace `--cpu-offload-gb` with `--kv-offloading-size`.

- [ ] **Step 6: verify and commit**

Run: `(cd apis/inferenceservice/kcl && kcl fmt . && kcl test . -Y settings-example.yaml) && task generate && python3 scripts/render_check.py --write; git diff --stat tests/golden`
Expected: every test passes; only `inferenceservice-complete.yaml` changes, with `fp8_per_tensor` and `--kv-offloading-size`.

```bash
git add apis/inferenceservice tests/golden
git commit -m "fix(inferenceservice): honour zero replicas and offload the KV cache, not the weights"
```

### Task 4: autoscaling ratios and credentials

**Files:** Modify `apis/inferenceservice/kcl/main.k:442,517-518,602-625`, `main_test.k`

- [ ] **Step 1: write the tests.** Append to `main_test.k`:

```python
# ---- Test: ratio triggers compare the value itself ----
# The KEDA default, AverageValue, divides by the replica count: a ratio that never
# exceeds 1 then asks for 2 replicas at most.
test_ratio_triggers_use_value = lambda {
    _triggers = [r for r in items if r.kind == "ScaledObject"][0].spec.triggers
    _ratios = [t for t in _triggers if "num_requests_running" in t.metadata.query or "kv_cache_usage_perc" in t.metadata.query]
    assert len(_ratios) == 2, "expected 2 ratio triggers"
    assert all_true([t?.metricType == "Value" for t in _ratios]), "ratio triggers must set metricType: Value"
}

# ---- Test: the serving pod holds no Secret and no API token ----
test_serving_pod_has_no_credentials = lambda {
    _pod = [r for r in items if r.kind == "Deployment"][0].spec.template.spec
    assert _pod.automountServiceAccountToken == False, "the serving pod must not mount an API token"
    assert not _pod.containers[0]?.envFrom, "the serving pod must not receive a Secret"
}
```

- [ ] **Step 2: see them fail**

Run: `cd apis/inferenceservice/kcl && kcl test . -Y settings-example.yaml`
Expected: both print `FAIL`.

- [ ] **Step 3: implement**

1. In the running-ratio trigger and the KV-cache trigger, add `metricType = "Value"` between `type = "prometheus"` and `metadata`. The queue trigger keeps the default: it is a count, not a ratio.
2. Line 442: `automountServiceAccountToken = _cloud == "gcp"`. GCP keeps its token in 1a. The Cloud Storage FUSE driver asks the kubelet for its own token (`tokenRequests` in its `CSIDriver`), so the mount should not need this one, but no GKE cluster is running to prove it and 1b removes the mount.
3. Delete lines 517 and 518, the `envFrom` of the **serving** container. The one on line 1297 stays: the preload Job needs the Hugging Face token.
4. Replace the comment above line 442 that calls the token harmless with: `# GCP only: Cloud Storage FUSE authenticates as this pod.`

- [ ] **Step 4: verify**

Run: `(cd apis/inferenceservice/kcl && kcl fmt . && kcl test . -Y settings-example.yaml | tail -1) && task generate && python3 scripts/render_check.py --write; task check`
Expected: `PASS: 49/49`, then `task check` exits 0 with `26/26 match`. Across the four goldens the diff holds eight added `metricType: Value`, three `automountServiceAccountToken: false` (AWS only), and no `envFrom` on a Deployment.

- [ ] **Step 5: commit and open the pull request**

```bash
git add apis/inferenceservice tests/golden
git commit -m "fix(inferenceservice): scale on ratios and drop credentials from the serving pod"
```

### Task 5: release v0.9.33 (**Owner**)

- [ ] Merge, then `git tag v0.9.33 && git push origin v0.9.33`.
- [ ] In `cloud-native-ref`, move the three package pins in `infrastructure/base/crossplane/configuration-{core,aws,gcp}/` and the clone tag in `apps/platform/app-wizard/app.yaml` together. Proof: `scripts/ci/tests/test-crossplane-configuration-pins.sh`.
- [ ] The App Wizard renders with its own function images (kcl v0.12.3, auto-ready v0.7.0, environment-configs v0.7.4). Move them to the host's versions in the same pull request.

---

# Proof: does a request start a stopped model?

### Task 6: run the wake-up on a local cluster

**Files:** Create `tests/scale-to-zero/{fake_vllm.py,platform.yaml,objects.yaml,run.sh}`

**Interfaces:**
- Produces: the wake query and the shape of the `backend` label, used by `_wakeQuery` in Task 8.

Standalone agentgateway 1.8.1 emitted colon-delimited `backend` labels such as `/llm:model:<name>:<idx>`, while the Kubernetes controller may emit slash-delimited labels (`llm/<name>/...`). The query to try first matches both shapes; Step 5 verifies the exact label from `build/backend-label.json`:

```promql
sum(increase(agentgateway_requests_total{backend=~"(/?llm[:/](model:)?)(<claim>|<claim>-base|<claim>-completions|<adapters>)([/:].*)?"}[2m]))
```

Measured on VictoriaMetrics v1.159.0 with imported samples:

| Case | `increase` | `increase_pure` |
|---|---|---|
| First sample ever, value 1 | 1 | 1 |
| First sample ever, value 40 | **0** | 40 |
| Known series at 57, no traffic | 0 | 0 |
| Known series, 57 then 58 | 1 | 1 |
| Series first seen at 57 by an empty store, no traffic | 0 | **57** |
| No series | no result, KEDA reads 0 | same |

`increase` misses only a burst of ten or more first requests, and the next request corrects it. `increase_pure` starts a GPU for nothing when the store is empty, so it is the second choice. Note that VictoriaMetrics' `increase` treats an initial sample `< 10` on an empty store as growth from zero and `>= 10` as a pre-existing series: Case 6 uses `kill 1` to verify a persisted-store restart (keeping the pod's `/data` `emptyDir`), while testing an empty store requires `rollout restart` after ensuring `>= 10` prior requests.

- [ ] **Step 1: write the fake model server, `tests/scale-to-zero/fake_vllm.py`**

```python
"""An OpenAI-shaped server with vLLM's two load metrics. `max_tokens` is the answer time in seconds."""
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

running = 0
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def reply(self, body, kind="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/metrics":
            labels = '{model_name="xplane-proof"}'
            self.reply(f"vllm:num_requests_running{labels} {running}\n"
                       f"vllm:num_requests_waiting{labels} 0\n".encode(), "text/plain")
        else:
            self.reply(b"{}")

    def do_POST(self):
        global running
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with lock:
            running += 1
        time.sleep(request.get("max_tokens", 0))
        with lock:
            running -= 1
        self.reply(json.dumps({
            "id": "proof", "object": "chat.completion", "created": 0, "model": request["model"],
            "choices": [{"index": 0, "finish_reason": "stop",
                         "message": {"role": "assistant", "content": "ok"}}],
            "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
        }).encode())


ThreadingHTTPServer(("", 8000), Handler).serve_forever()
```

- [ ] **Step 2: write the platform, `tests/scale-to-zero/platform.yaml`**

```yaml
apiVersion: v1
kind: Namespace
metadata: {name: ai-gateway}
---
apiVersion: v1
kind: Namespace
metadata:
  name: llm
  labels: {pod-security.kubernetes.io/enforce: restricted}
---
apiVersion: v1
kind: Namespace
metadata: {name: observability}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: ai-gateway, namespace: ai-gateway}
spec:
  gatewayClassName: agentgateway
  listeners:
    - name: http
      port: 8080
      protocol: HTTP
      allowedRoutes:
        namespaces: {from: All}
        kinds:
          - {group: agentgateway.dev, kind: AgentgatewayModel}
          - {group: gateway.networking.k8s.io, kind: HTTPRoute}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: victoria-metrics, namespace: observability}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: proof-victoria-metrics}
rules:
  - {apiGroups: [""], resources: [pods], verbs: [get, list, watch]}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: proof-victoria-metrics}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: proof-victoria-metrics}
subjects: [{kind: ServiceAccount, name: victoria-metrics, namespace: observability}]
---
apiVersion: v1
kind: ConfigMap
metadata: {name: scrape, namespace: observability}
data:
  scrape.yaml: |
    global: {scrape_interval: 30s}
    scrape_configs:
      - job_name: ai-gateway
        kubernetes_sd_configs: [{role: pod, namespaces: {names: [ai-gateway]}}]
        relabel_configs:
          - {source_labels: [__meta_kubernetes_pod_container_port_name], regex: metrics, action: keep}
          - {source_labels: [__meta_kubernetes_pod_name], target_label: pod}
      - job_name: vllm
        kubernetes_sd_configs: [{role: pod, namespaces: {names: [llm]}}]
        relabel_configs:
          - {source_labels: [__meta_kubernetes_pod_container_port_name], regex: http, action: keep}
---
# Same Service name and port as the platform, so the rendered ScaledObject is used unchanged.
apiVersion: v1
kind: Service
metadata: {name: vmsingle-victoria-metrics-k8s-stack, namespace: observability}
spec:
  selector: {app: victoria-metrics}
  ports: [{port: 8428}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: victoria-metrics, namespace: observability}
spec:
  selector: {matchLabels: {app: victoria-metrics}}
  template:
    metadata: {labels: {app: victoria-metrics}}
    spec:
      serviceAccountName: victoria-metrics
      containers:
        - name: victoria-metrics
          image: victoriametrics/victoria-metrics:v1.159.0
          args: [-promscrape.config=/scrape/scrape.yaml, -storageDataPath=/data]
          ports: [{containerPort: 8428}]
          volumeMounts: [{name: scrape, mountPath: /scrape}, {name: data, mountPath: /data}]
      volumes: [{name: scrape, configMap: {name: scrape}}, {name: data, emptyDir: {}}]
```

- [ ] **Step 3: write the objects under test, `tests/scale-to-zero/objects.yaml`.** They are deleted in Task 9, once the composition renders them.

```yaml
# A reduced copy of what release 1b renders, so the proof runs before 1b is written.
apiVersion: v1
kind: Service
metadata: {name: xplane-proof, namespace: llm}
spec:
  selector: {app.kubernetes.io/name: xplane-proof}
  ports: [{name: http, port: 8000, targetPort: http}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: xplane-proof, namespace: llm}
spec:
  selector: {matchLabels: {app.kubernetes.io/name: xplane-proof}}
  strategy: {type: Recreate}
  template:
    metadata: {labels: {app.kubernetes.io/name: xplane-proof}}
    spec:
      automountServiceAccountToken: false
      securityContext: {runAsNonRoot: true, runAsUser: 1001, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: vllm
          image: docker.io/library/python:3.13-alpine
          command: [python3, /fake/fake_vllm.py]
          ports: [{containerPort: 8000, name: http}]
          readinessProbe: {httpGet: {path: /health, port: http}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts:
            - {name: base, mountPath: /models/base, readOnly: true}
            - {name: fake, mountPath: /fake, readOnly: true}
      volumes:
        - {name: base, image: {reference: "docker.io/library/busybox:1.37"}}
        - {name: fake, configMap: {name: fake-vllm}}
---
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata: {name: xplane-proof, namespace: llm}
spec:
  scaleTargetRef: {apiVersion: apps/v1, kind: Deployment, name: xplane-proof}
  minReplicaCount: 0
  maxReplicaCount: 1
  pollingInterval: 15
  cooldownPeriod: 60
  triggers:
    - type: prometheus
      metadata:
        serverAddress: http://vmsingle-victoria-metrics-k8s-stack.observability.svc:8428
        query: sum(increase(agentgateway_requests_total{backend=~"(/?llm[:/](model:)?)(xplane-proof|xplane-proof-base|xplane-proof-completions)([/:].*)?"}[2m]))
        threshold: "1000000"
        activationThreshold: "0"
    - type: prometheus
      metadata:
        serverAddress: http://vmsingle-victoria-metrics-k8s-stack.observability.svc:8428
        query: sum(vllm:num_requests_running{model_name="xplane-proof"}) + sum(vllm:num_requests_waiting{model_name="xplane-proof"})
        threshold: "8"
        activationThreshold: "0"
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayModel
metadata: {name: xplane-proof, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  provider: Custom
  custom:
    backendRef: {group: "", kind: Service, name: xplane-proof, port: 8000}
    formats: [{type: Completions}]
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayBackend
metadata: {name: xplane-proof-completions, namespace: llm}
spec:
  ai:
    provider:
      custom:
        backendRef: {group: "", kind: Service, name: xplane-proof, port: 8000}
        formats: [{type: Completions}]
        model: xplane-proof
  policies: {ai: {routes: {/v1/completions: Detect}}}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: xplane-proof-completions, namespace: llm}
spec:
  parentRefs: [{group: gateway.networking.k8s.io, kind: Gateway, name: ai-gateway, namespace: ai-gateway}]
  rules:
    - matches: [{path: {type: Exact, value: /v1/completions}}]
      backendRefs: [{group: agentgateway.dev, kind: AgentgatewayBackend, name: xplane-proof-completions}]
```

- [ ] **Step 4: write `tests/scale-to-zero/run.sh`, then `chmod +x` it**

```bash
#!/usr/bin/env bash
# Prove start-on-request and stop-when-idle with the real gateway controller, KEDA and
# VictoriaMetrics. Usage: run.sh up | objects | test. Needs docker, k3d, helm, kubectl, crossplane.
set -euo pipefail
cd "$(dirname "$0")/../.."
here=tests/scale-to-zero
k() { kubectl --context k3d-scale-to-zero "$@"; }

up() {
  k3d cluster create scale-to-zero --image rancher/k3s:v1.37.4-k3s1 --wait \
    --k3s-arg '--disable=traefik@server:0'
  k apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/experimental-install.yaml
  helm --kube-context k3d-scale-to-zero upgrade --install agentgateway-crds \
    oci://cr.agentgateway.dev/charts/agentgateway-crds --version v1.8.1 -n agentgateway-system --create-namespace
  helm --kube-context k3d-scale-to-zero upgrade --install agentgateway \
    oci://cr.agentgateway.dev/charts/agentgateway --version v1.8.1 -n agentgateway-system --wait
  helm --kube-context k3d-scale-to-zero upgrade --install keda keda \
    --repo https://kedacore.github.io/charts --version 2.21.2 -n keda --create-namespace --wait
  k apply -f "$here/platform.yaml"
  k -n ai-gateway wait gateway/ai-gateway --for=condition=Programmed --timeout=180s
  k -n observability rollout status deployment/victoria-metrics --timeout=180s
  k -n llm create configmap fake-vllm --from-file="$here/fake_vllm.py" --dry-run=client -o yaml | k apply -f -
  objects
}

objects() {
  mkdir -p build
  if [ -e "$here/objects.yaml" ]; then
    cp "$here/objects.yaml" build/proof.yaml
  else
    digest=$(docker buildx imagetools inspect busybox:1.37 --format '{{.Manifest.Digest}}')
    sed "s#WEIGHTS_IMAGE#docker.io/library/busybox@$digest#" "$here/claim.yaml" > build/proof-claim.yaml
    crossplane render build/proof-claim.yaml apis/inferenceservice/composition-aws.yaml functions.yaml \
      --extra-resources examples/environmentconfig.yaml | python3 "$here/prepare.py" > build/proof.yaml
  fi
  deploy
}

# The field manager stands in for Crossplane, which applies with server-side apply.
deploy() { k apply --server-side --force-conflicts --field-manager=composition -f build/proof.yaml; }

replicas() { k -n llm get deployment xplane-proof -o jsonpath='{.spec.replicas}'; }
until_replicas() { # <count> <seconds>
  local end=$((SECONDS + $2))
  until [ "$(replicas)" = "$1" ]; do
    [ "$SECONDS" -lt "$end" ] || { echo "FAIL: replicas=$(replicas), want $1 within $2 s"; exit 1; }
    sleep 2
  done
}
stays_at() { # <count> <seconds>
  local end=$((SECONDS + $2))
  while [ "$SECONDS" -lt "$end" ]; do
    [ "$(replicas)" = "$1" ] || { echo "FAIL: replicas=$(replicas), want $1 for $2 s"; exit 1; }
    sleep 2
  done
}
ask() { # <path> <answer time in seconds>; prints the HTTP status
  curl -s -o /dev/null -w '%{http_code}\n' "localhost:18080$1" -H 'Content-Type: application/json' \
    -d "{\"model\":\"xplane-proof\",\"prompt\":\"hi\",\"max_tokens\":$2,\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"
}
query() {
  k -n observability exec deployment/victoria-metrics -- \
    wget -qO- "http://127.0.0.1:8428/api/v1/query?query=$1"
}
forward() {
  k -n ai-gateway port-forward service/ai-gateway 18080:8080 >/dev/null &
  forward_pid=$!
  trap 'kill "$forward_pid" 2>/dev/null || true' EXIT
  sleep 3
}

run_tests() {
  forward
  echo "1. a new claim settles at zero and stays there without traffic"
  until_replicas 0 180; stays_at 0 180

  echo "2. the first request ever answers 503 and starts the model"
  [ "$(ask /v1/chat/completions 0)" = 503 ]
  until_replicas 1 75
  query agentgateway_requests_total | tee build/backend-label.json; echo
  k -n llm rollout status deployment/xplane-proof --timeout=180s
  [ "$(ask /v1/chat/completions 0)" = 200 ]
  k -n llm exec deployment/xplane-proof -- test -e /models/base/bin/busybox
  if k -n llm exec deployment/xplane-proof -- touch /models/base/x 2>/dev/null; then
    echo "FAIL: the weights are writable"; exit 1
  fi

  echo "3. an answer longer than the wake window and idleSeconds is not cut"
  [ "$(ask /v1/chat/completions 270)" = 200 ]

  echo "4. it stops when idle, and a request on the existing series starts it again"
  until_replicas 0 300
  ask /v1/chat/completions 0; until_replicas 1 75
  until_replicas 0 300

  echo "5. autocomplete starts it too"
  ask /v1/completions 0; until_replicas 1 75
  until_replicas 0 300

  echo "6. restarting the metrics store (persisted) or the gateway does not start it"
  # `kill 1` restarts the container in place and preserves `/data` (persisted store).
  # To test an empty store instead, ensure >= 10 prior requests first (VictoriaMetrics'
  # `increase` heuristic treats an initial sample < 10 as growth from zero), then run
  # `k -n observability rollout restart deployment/victoria-metrics` and verify `stays_at 0 180`.
  k -n observability exec deployment/victoria-metrics -- kill 1
  stays_at 0 180
  k -n ai-gateway rollout restart deployment/ai-gateway
  k -n ai-gateway rollout status deployment/ai-gateway --timeout=120s
  stays_at 0 180

  echo "7. forced on, forced off, and the composition keeps the annotation"
  k -n llm annotate scaledobject/xplane-proof autoscaling.keda.sh/paused-replicas=1
  until_replicas 1 60; deploy; stays_at 1 150
  k -n llm annotate --overwrite scaledobject/xplane-proof autoscaling.keda.sh/paused-replicas=0
  until_replicas 0 60; deploy; stays_at 0 60
  k -n llm annotate scaledobject/xplane-proof autoscaling.keda.sh/paused-replicas-
  echo "PASS"
}

case "${1:-}" in
  up) up ;;
  objects) objects ;;
  test) run_tests ;;
  *) echo "usage: run.sh up | objects | test" >&2; exit 2 ;;
esac
```

- [ ] **Step 5: run it**

```bash
tests/scale-to-zero/run.sh up && tests/scale-to-zero/run.sh test
```

Expected: the seven headings, then `PASS`, in about 45 minutes, most of it waiting. `build/backend-label.json` holds the real label. Verify it matches the regex (slash- or colon-delimited, e.g. `llm/xplane-proof...` or `/llm:model:xplane-proof:0`); if not, correct the pattern in `objects.yaml` and in Task 8, and run again. Also exercise Plan 1b's canary `AgentgatewayModel` shape (`Internal` concrete model with `match.model: <claim>` + `Public` `virtualModel`) against the same controller in Task 9 so `Accepted=True` is proven.

- [ ] **Step 6: decide**

| Result | Next |
|---|---|
| `PASS` | Continue |
| Case 2, 4 or 5 fails with a correct label | Replace `increase` by `increase_pure`, run again |
| Case 6 fails with `increase_pure` | **Stop.** No query is reliable. The fallback in the spec is a manual start with automatic stop, and the owner decides |
| Case 7 fails after `deploy` | **Stop.** The composition would fight the operator |

- [ ] **Step 7: record and commit.** Put the output of the run and the label in the pull request.

```bash
git add tests/scale-to-zero
git commit -m "test(inferenceservice): prove start on request on a local cluster"
```

**Owner:** `k3d cluster delete scale-to-zero` when Task 9 is done too.

---

# Release 1b: the slim API, v0.10.0

### Task 7: the new API

**Files:**
- Modify: `apis/inferenceservice/definition.yaml:23-589` (the `spec` schema; keep `openAPIV3Schema:` on lines 20-22), `examples/inferenceservice-{basic,complete,gcp}.yaml`
- Delete: `examples/inferenceservice-endpointpicker.yaml`, `tests/golden/inferenceservice-endpointpicker.yaml`

Beyond the spec's list, three more fields go. `scaling.cooldownSeconds` is renamed `idleSeconds`. `pollingIntervalSeconds` and `queueLengthThreshold` have no use with the new triggers: the interval is 15 s, and the threshold is `maxNumSeqs`. `securityContext` let a claim weaken the pod.

- [ ] **Step 1: replace everything from `spec:` to the line before `status:` with**

```yaml
            spec:
              type: object
              required: [model]
              x-kubernetes-validations:
                - rule: "!has(self.scaling) || self.scaling.minReplicas <= self.scaling.maxReplicas"
                  message: "scaling.minReplicas must be <= scaling.maxReplicas"
                - rule: "!has(self.gateway) || self.gateway.enabled || (!has(self.gateway.canaries) && !self.gateway.completions)"
                  message: "gateway.canaries and gateway.completions require gateway.enabled"
                - rule: "!has(self.gateway) || !has(self.gateway.canaries) || (has(self.loraAdapters) && self.gateway.canaries.all(c, self.loraAdapters.exists(a, a.name == c.adapter)))"
                  message: "every gateway.canaries[].adapter must match a loraAdapters[].name"
                - rule: "!has(self.gateway) || !has(self.gateway.canaries) || self.gateway.canaries.all(c, self.gateway.canaries.filter(x, x.adapter == c.adapter).size() == 1)"
                  message: "gateway.canaries[].adapter names must be distinct"
                - rule: "!has(self.gateway) || !has(self.gateway.canaries) || self.gateway.canaries.map(c, c.weightPercent).sum() <= 99"
                  message: "gateway.canaries[].weightPercent must sum to <= 99, so the base model keeps traffic"
                # vLLM reads `--a_b` as `--a-b`, so the shape is checked before the names.
                - rule: '!has(self.engineArgs) || self.engineArgs.all(a, a.matches("^--[a-z0-9.-]+(=.*)?$"))'
                  message: "each engineArgs entry is one token, --flag or --flag=value, in lower case with dashes"
                - rule: '!has(self.engineArgs) || self.engineArgs.all(a, !a.matches("^--(model|served-model-name|revision|code-revision|tokenizer|tokenizer-revision|trust-remote-code|config|download-dir|load-format|model-loader-extra-config|max-model-len|max-num-seqs|gpu-memory-utilization|quantization|kv-offloading-size|kv-offloading-backend|cpu-offload-gb|enable-auto-tool-choice|tool-call-parser|reasoning-parser|enable-lora|max-loras|max-lora-rank|lora-modules|host|port|api-key)([.=].*)?$"))'
                  message: "engineArgs contains a flag the composition manages or forbids; use the matching spec field (see the README)"
              properties:
                model:
                  type: object
                  required: [image]
                  properties:
                    image:
                      type: string
                      maxLength: 512
                      pattern: '^[a-z0-9.:-]+/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$'
                      description: Image that holds the model files at its root, by digest. Mounted read-only at /models/base.
                    contextWindow:
                      type: integer
                      minimum: 1024
                      default: 4096
                      description: Longest prompt plus answer, in tokens (--max-model-len).
                    maxNumSeqs:
                      type: integer
                      minimum: 1
                      default: 64
                      description: Requests one pod runs at once (--max-num-seqs). Also the load per pod at which another is added.
                    toolCallParser:
                      type: string
                      maxLength: 63
                      description: vLLM tool-call parser, for example hermes. Coding clients need one.
                    reasoningParser:
                      type: string
                      maxLength: 63
                      description: vLLM reasoning parser, for example qwen3.
                engineArgs:
                  type: array
                  maxItems: 16
                  description: Extra vLLM flags, each as --flag or --flag=value, added after the managed ones.
                  items:
                    type: string
                    maxLength: 256
                gpu:
                  type: object
                  properties:
                    count: {type: integer, minimum: 1, maximum: 8, default: 1}
                scaling:
                  type: object
                  default: {}
                  properties:
                    minReplicas:
                      type: integer
                      minimum: 0
                      default: 0
                      description: 0 stops the model when idle. The first request then gets a 503 and starts it.
                    maxReplicas: {type: integer, minimum: 1, default: 1}
                    idleSeconds:
                      type: integer
                      minimum: 300
                      default: 1800
                      description: Time without traffic before the model stops.
                cache:
                  type: object
                  properties:
                    kvOffload:
                      type: object
                      description: Keeps evicted KV cache in host memory (--kv-offloading-size).
                      properties:
                        enabled: {type: boolean, default: false}
                        sizeGB: {type: integer, minimum: 1, default: 16}
                # The maxItems and maxLength bounds keep the CEL cost estimate of the canary
                # rules within the API server's budget.
                loraAdapters:
                  type: array
                  maxItems: 8
                  items:
                    type: object
                    required: [name, image]
                    properties:
                      name:
                        type: string
                        maxLength: 63
                        pattern: '^xplane-[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
                        description: Model name clients send. Also the name of its AgentgatewayModel.
                      image:
                        type: string
                        maxLength: 512
                        pattern: '^[a-z0-9.:-]+/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$'
                        description: Image that holds the adapter files at its root, by digest.
                gateway:
                  type: object
                  properties:
                    enabled:
                      type: boolean
                      default: false
                      description: Publish the model on the ai-gateway.
                    completions:
                      type: boolean
                      default: false
                      description: Send the gateway's /v1/completions (autocomplete) to this model. One claim per gateway.
                    canaries:
                      type: array
                      maxItems: 4
                      description: Share of the base model's traffic sent to an adapter.
                      items:
                        type: object
                        required: [adapter, weightPercent]
                        properties:
                          adapter: {type: string, maxLength: 63}
                          weightPercent: {type: integer, minimum: 1, maximum: 99}
                resources:
                  type: object
                  description: CPU and memory of the vLLM container. The GPU is added.
                  properties:
                    requests: {type: object, x-kubernetes-preserve-unknown-fields: true}
                    limits: {type: object, x-kubernetes-preserve-unknown-fields: true}
                healthProbes:
                  type: object
                  properties:
                    liveness: &probe
                      type: object
                      properties:
                        initialDelaySeconds: {type: integer, minimum: 0}
                        periodSeconds: {type: integer, minimum: 1}
                        timeoutSeconds: {type: integer, minimum: 1}
                        failureThreshold: {type: integer, minimum: 1}
                    readiness: *probe
                networkPolicies:
                  type: object
                  description: CiliumNetworkPolicy rules added to the defaults. They cannot remove one.
                  properties:
                    ingress:
                      type: array
                      items: {type: object, x-kubernetes-preserve-unknown-fields: true}
                    egress:
                      type: array
                      items: {type: object, x-kubernetes-preserve-unknown-fields: true}
                observability:
                  type: object
                  properties:
                    metrics:
                      type: object
                      properties:
                        interval: {type: string, default: 30s}
                    alertingRules:
                      type: object
                      description: Replaces the default alerts.
                      properties:
                        groups:
                          type: array
                          items: {type: object, x-kubernetes-preserve-unknown-fields: true}
```

- [ ] **Step 2: correct the status schema.** Delete `phase`, which nothing sets. `modelEndpoint` is described as `OpenAI-compatible URL of the ai-gateway, set when spec.gateway.enabled.` In the description of `servedModels`, end with `the Serving condition says whether the model runs.`

- [ ] **Step 3: write the examples**

`examples/inferenceservice-basic.yaml`:

```yaml
---
# The smallest claim: one model image, one GPU, stopped until the first request.
apiVersion: cloud.ogenki.io/v1alpha1
kind: InferenceService
metadata:
  name: xplane-example
  namespace: llm
spec:
  model:
    image: registry.example/xplane-models/example@sha256:0000000000000000000000000000000000000000000000000000000000000001
    contextWindow: 32768
    maxNumSeqs: 8
  gateway:
    enabled: true
```

`examples/inferenceservice-gcp.yaml` is the same claim named `xplane-example-gcp`, with the comment `# The same claim as inferenceservice-basic.yaml, rendered with the GCP Composition.`

`examples/inferenceservice-complete.yaml`:

```yaml
---
# Every field of the API.
apiVersion: cloud.ogenki.io/v1alpha1
kind: InferenceService
metadata:
  name: xplane-coder
  namespace: llm
spec:
  model:
    image: registry.example/xplane-models/coder@sha256:0000000000000000000000000000000000000000000000000000000000000001
    contextWindow: 32768
    maxNumSeqs: 32
    toolCallParser: hermes
    reasoningParser: qwen3
  engineArgs:
    - --enforce-eager
  gpu:
    count: 1
  scaling:
    minReplicas: 1
    maxReplicas: 3
    idleSeconds: 900
  cache:
    kvOffload:
      enabled: true
      sizeGB: 16
  loraAdapters:
    - name: xplane-coder-sql
      image: registry.example/xplane-models/coder-sql@sha256:0000000000000000000000000000000000000000000000000000000000000002
  gateway:
    enabled: true
    completions: true
    canaries:
      - adapter: xplane-coder-sql
        weightPercent: 15
  resources:
    requests:
      cpu: "2"
      memory: 12Gi
    limits:
      cpu: "4"
      memory: 14Gi
  healthProbes:
    readiness:
      initialDelaySeconds: 10
  networkPolicies:
    ingress:
      - fromEndpoints:
          - matchLabels:
              io.kubernetes.pod.namespace: batch
              app.kubernetes.io/name: evaluator
        toPorts:
          - ports:
              - port: "8000"
                protocol: TCP
  observability:
    metrics:
      interval: 15s
```

- [ ] **Step 4: verify the schema**

Run: `git rm examples/inferenceservice-endpointpicker.yaml tests/golden/inferenceservice-endpointpicker.yaml && task schema`
Expected: `Valid: 25, Invalid: 0`. The renders are broken until Task 8, so there is no commit yet.

### Task 8: the new module

**Files:** Replace `apis/inferenceservice/kcl/{settings-example.yaml,main_test.k,main.k}`

**Interfaces:**
- Consumes: the wake query proven in Task 6; the names `ai-gateway`/`ai-gateway` from spec 3; images with files at their root from spec 2.
- Produces: `AgentgatewayModel` objects named after the claim and its adapters. Spec 3's Gateway must allow both `AgentgatewayModel` and `HTTPRoute` from namespace `llm` on its listener.

- [ ] **Step 1: write the fixture, `settings-example.yaml`**

```yaml
kcl_options:
  - key: params
    value:
      ctx:
        "apiextensions.crossplane.io/environment":
          cloud: aws
          privateDomainName: priv.example.com
      dxr:
        apiVersion: cloud.ogenki.io/v1alpha1
        kind: InferenceService
        metadata: {name: xplane-coder, namespace: llm}
      # A stopped model whose objects are all accepted.
      ocds:
        xplane-coder-deployment:
          Resource:
            metadata: {name: xplane-coder}
            spec: {replicas: 0}
            status:
              conditions: [{type: Available, status: "True"}]
        xplane-coder-model:
          Resource:
            status:
              parents: [{conditions: [{type: Accepted, status: "True"}]}]
      oxr:
        metadata: {name: xplane-coder, namespace: llm}
        spec:
          model:
            image: registry.example/xplane-models/coder@sha256:0000000000000000000000000000000000000000000000000000000000000001
            contextWindow: 32768
            maxNumSeqs: 8
            toolCallParser: hermes
            reasoningParser: qwen3
          engineArgs: ["--enforce-eager"]
          scaling: {minReplicas: 0, maxReplicas: 2, idleSeconds: 900}
          cache:
            kvOffload: {enabled: true, sizeGB: 4}
          loraAdapters:
            - name: xplane-coder-sql
              image: registry.example/xplane-models/coder-sql@sha256:0000000000000000000000000000000000000000000000000000000000000002
            - name: xplane-coder-docs
              image: registry.example/xplane-models/coder-docs@sha256:0000000000000000000000000000000000000000000000000000000000000003
          gateway:
            enabled: true
            completions: true
            canaries:
              - {adapter: xplane-coder-sql, weightPercent: 15}
          healthProbes:
            readiness: {initialDelaySeconds: 0}
          networkPolicies:
            ingress:
              - fromEndpoints: [{matchLabels: {app.kubernetes.io/name: evaluator}}]
```

- [ ] **Step 2: write the tests, `main_test.k`**

```python
# Run: kcl test . -Y settings-example.yaml
import file
import regex
import yaml

_kind = lambda kind: str -> [any] {
    [r for r in items if r.kind == kind]
}
_pod = lambda -> any {
    _kind("Deployment")[0].spec.template.spec
}
_named = lambda kind: str, name: str -> any {
    [r for r in _kind(kind) if r.metadata.name == name][0]
}

test_weights_are_read_only_images = lambda {
    _spec = _pod()
    _images = {v.name: v.image.reference for v in _spec.volumes if v?.image}
    assert _images["base"] == option("params").oxr.spec.model.image
    assert len(_images) == 3, "one image volume for the base model and one per adapter"
    _mounts = {m.mountPath: m for m in _spec.containers[0].volumeMounts}
    assert all_true([_mounts[p].readOnly for p in ["/models/base", "/models/loras/xplane-coder-sql", "/models/loras/xplane-coder-docs"]])
    assert not any_true([v?.persistentVolumeClaim != Undefined for v in _spec.volumes]), "weights never come from a shared volume"
}

test_pod_holds_no_credentials = lambda {
    _spec = _pod()
    assert _spec.automountServiceAccountToken == False
    assert _kind("ServiceAccount")[0].automountServiceAccountToken == False
    assert not _spec.containers[0]?.envFrom
    assert not any_true([e?.valueFrom != Undefined for e in _spec.containers[0].env])
    assert len(_kind("ExternalSecret")) == 0
}

test_pod_is_restricted = lambda {
    _spec = _pod()
    _container = _spec.containers[0].securityContext
    assert _spec.securityContext.runAsNonRoot and _spec.securityContext.seccompProfile.type == "RuntimeDefault"
    assert _container.readOnlyRootFilesystem and not _container.allowPrivilegeEscalation
    assert _container.capabilities.drop == ["ALL"]
}

test_pod_is_offline = lambda {
    _env = {e.name: e.value for e in _pod().containers[0].env}
    assert _env["HF_HUB_OFFLINE"] == "1" and _env["TRANSFORMERS_OFFLINE"] == "1"
}

test_vllm_image_is_pinned_by_digest = lambda {
    assert regex.match(_VLLM_IMAGE, "^vllm/vllm-openai:v[0-9.]+@sha256:[a-f0-9]{64}$")
}

test_zero_is_kept = lambda {
    assert _default(0, 1) == 0 and _default(Undefined, 1) == 1 and _default(None, 1) == 1
    assert _kind("ScaledObject")[0].spec.minReplicaCount == 0
    assert _pod().containers[0].readinessProbe.initialDelaySeconds == 0
}

test_startup_probe_allows_15_minutes = lambda {
    _startup = _pod().containers[0].startupProbe
    assert _startup.periodSeconds * _startup.failureThreshold == 900
}

test_gpu_and_replicas = lambda {
    _res = _pod().containers[0].resources
    assert _res.requests == {cpu = "2", memory = "10Gi", "nvidia.com/gpu" = "1"}
    assert _res.limits == {cpu = "4", memory = "13Gi", "nvidia.com/gpu" = "1"}
    assert not _kind("Deployment")[0].spec?.replicas, "KEDA owns the replica count"
}

# KEDA fires when a query is above activationThreshold, so one request must be enough.
test_triggers = lambda {
    _spec = _kind("ScaledObject")[0].spec
    assert _spec.cooldownPeriod == 900 and _spec.maxReplicaCount == 2
    assert len(_spec.triggers) == 2
    assert all_true([t.metadata.activationThreshold == "0" for t in _spec.triggers])
    _wake = _spec.triggers[0].metadata
    assert _wake.query == "sum(increase(agentgateway_requests_total{backend=~\"(/?llm[:/](model:)?)(xplane-coder|xplane-coder-base|xplane-coder-completions|xplane-coder-sql|xplane-coder-docs)([/:].*)?\"}[2m]))"
    _busy = _spec.triggers[1].metadata
    assert _busy.query == "sum(vllm:num_requests_running{model_name=\"xplane-coder\"}) + sum(vllm:num_requests_waiting{model_name=\"xplane-coder\"})"
    assert _busy.threshold == "8", "another pod is added when each one is full"
}

test_serving_condition = lambda {
    _reason = lambda deployment: any -> str {
        _servingFor(deployment).reason
    }
    _available = {conditions = [{type = "Available", status = "True"}]}
    assert _reason(None) == "Stopped"
    assert _reason({spec = {replicas = 0}, status = _available}) == "Stopped", "a Deployment at zero is Available"
    assert _reason({
        spec = {replicas = 1}
    }) == "Starting"
    assert _reason({spec = {replicas = 1}, status = _available}) == "Available"
}

test_stopped_model_is_ready = lambda {
    assert _kind("Deployment")[0].metadata.annotations["krm.kcl.dev/ready"] == "True"
    assert _kind("Conditions")[0].conditions[0].condition.reason == "Stopped"
}

test_canary_models = lambda {
    _public = _named("AgentgatewayModel", "xplane-coder").spec
    assert [[t.modelRef.name, t.model, t.weight] for t in _public.virtualModel.weighted.targets] == [["xplane-coder-base", "xplane-coder", 85], ["xplane-coder-sql", "xplane-coder-sql", 15]]
    _base = _named("AgentgatewayModel", "xplane-coder-base").spec
    assert _base.visibility == "Internal" and _base.match.model == "xplane-coder"
    assert _base.custom.backendRef.name == "xplane-coder"
    assert [f.type for f in _base.custom.formats] == ["Completions"]
    assert len(_kind("AgentgatewayModel")) == 4, "public, base and one per adapter"
}

test_model_is_ready_when_accepted = lambda {
    assert _named("AgentgatewayModel", "xplane-coder").metadata.annotations["krm.kcl.dev/ready"] == "True"
    assert not _named("AgentgatewayModel", "xplane-coder-base").metadata.annotations?["krm.kcl.dev/ready"]
}

test_completions_route = lambda {
    _rule = _kind("HTTPRoute")[0].spec.rules[0]
    assert _rule.matches[0].path == {type = "Exact", value = "/v1/completions"}
    _backend = _named("AgentgatewayBackend", _rule.backendRefs[0].name).spec
    assert _backend.ai.provider.custom.model == "xplane-coder"
    assert _backend.policies.ai.routes == {"/v1/completions" = "Detect"}
}

test_network_policy = lambda {
    _spec = _kind("CiliumNetworkPolicy")[0].spec
    _peers = [r.fromEndpoints[0].matchLabels for r in _spec.ingress]
    assert _peers[0] == {"io.kubernetes.pod.namespace" = "ai-gateway", "gateway.networking.k8s.io/gateway-name" = "ai-gateway"}
    assert _peers[1]["app.kubernetes.io/name"] == "vmagent"
    assert _peers[2]["app.kubernetes.io/name"] == "evaluator", "a claim adds peers to the defaults"
    assert len(_spec.egress) == 1 and [p.port for p in _spec.egress[0].toPorts[0].ports] == ["53", "53"], "DNS is the only egress"
}

test_args = lambda {
    _args = _pod().containers[0].args
    assert _args == _managedVllmArgs + ["--enforce-eager"], "engineArgs come last"
    _value = lambda flag: str -> str {
        [_args[i + 1] for i in range(len(_args) - 1) if _args[i] == flag][0]
    }
    assert _value("--model") == "/models/base" and _value("--served-model-name") == "xplane-coder"
    assert _value("--kv-offloading-size") == "4" and _value("--reasoning-parser") == "qwen3"
}

# Every flag the module sets must be refused in spec.engineArgs.
test_managed_flags_are_refused = lambda {
    _rules = yaml.decode(file.read("../definition.yaml")).spec.versions[0].schema.openAPIV3Schema.properties.spec["x-kubernetes-validations"]
    _refused = [v.rule for v in _rules if "!a.matches" in v.rule][0]
    _pattern = _refused.split("\"")[1]
    _missing = [a for a in _managedVllmArgs if a.startswith("--") and not regex.match(a, _pattern)]
    assert _missing == [], "add to the engineArgs rule: {}".format(_missing)
    assert all_true([regex.match(a, _pattern) for a in ["--trust-remote-code", "--code-revision=x", "--config=/tmp/x", "--model-loader-extra-config.a=1"]])
    assert not regex.match("--enforce-eager", _pattern)
}

test_status = lambda {
    _status = _kind("InferenceService")[0].status
    assert _status.modelEndpoint == "https://llm.priv.example.com/v1"
    assert _status.servedModelsSummary == "xplane-coder,xplane-coder-sql,xplane-coder-docs"
    assert _status.servedModels[1].canaryWeightPercent == 15 and not _status.servedModels[2]?.canaryWeightPercent
}
```

- [ ] **Step 3: see them fail**

Run: `cd apis/inferenceservice/kcl && kcl test . -Y settings-example.yaml`
Expected: errors about names the old module does not define, such as `_VLLM_IMAGE`.

- [ ] **Step 4: write the module, `main.k`**

```python
# InferenceService: one vLLM model on a GPU node, stopped when idle, published on ai-gateway.
#
# Conditional resources are appended as `_x = [{...}]; _items += _x`: function-kcl #285
# drops resources when a dict is changed after it was created.
oxr = option("params").oxr
ocds = option("params").ocds
envConfig = option("params").ctx["apiextensions.crossplane.io/environment"]

_cloud = envConfig?.cloud
_privateDomain = envConfig?.privateDomainName or "priv.cloud.ogenki.io"
_name = oxr.metadata.name
_namespace = oxr.metadata.namespace

# A default applies only when the field is unset. `or` also replaces 0.
_default = lambda value: any, fallback: any -> any {
    fallback if value in [None, Undefined] else value
}

_VLLM_IMAGE = "vllm/vllm-openai:v0.35.0@sha256:626d4b152473e627bf5e90e91e4e37a654e9e3701c27926e89acec55a6cc3c56"
_VLLM_PORT = 8000
_GPU_POOL = "gpu-l4"
_GATEWAY = "ai-gateway"
_GATEWAY_NAMESPACE = "ai-gateway"
_PROMETHEUS = "http://vmsingle-victoria-metrics-k8s-stack.observability.svc:8428"

_gpuCount = _default(oxr.spec.gpu?.count, 1)
_maxNumSeqs = _default(oxr.spec.model?.maxNumSeqs, 64)
_minReplicas = _default(oxr.spec.scaling?.minReplicas, 0)
_maxReplicas = _default(oxr.spec.scaling?.maxReplicas, 1)
_idleSeconds = _default(oxr.spec.scaling?.idleSeconds, 1800)
_loraAdapters = oxr.spec?.loraAdapters or []
_gatewayEnabled = oxr.spec?.gateway?.enabled or False
_completionsEnabled = _gatewayEnabled and (oxr.spec?.gateway?.completions or False)
_canaries = oxr.spec?.gateway?.canaries or []

_appLabels = {
    "app.kubernetes.io/name" = _name
    "app.kubernetes.io/instance" = _name
    "app.kubernetes.io/component" = "inference"
    "app.kubernetes.io/part-of" = "ai"
}

# --- Observed state and readiness -------------------------------------------------------
_observed = lambda suffix: str -> any {
    ocds[_name + "-" + suffix]?.Resource if _name + "-" + suffix in ocds else None
}
_hasCondition = lambda conditions: any, ctype: str -> bool {
    any_true([c?.type == ctype and c?.status == "True" for c in conditions or []])
}
_accepted = lambda obj: any -> bool {
    _hasCondition(obj?.status?.parents?[0]?.conditions, "Accepted")
}
_applied = lambda obj: any -> bool {
    any_true([c?.status == "True" and (c?.type or "").endswith("/Applied") for c in obj?.status?.conditions or []])
}

_metadata = lambda name: str, suffix: str, ready: bool -> any {
    {
        name = name
        namespace = _namespace
        annotations = {
            "krm.kcl.dev/composition-resource-name" = _name + "-" + suffix
            if ready:
                "krm.kcl.dev/ready" = "True"
        }
        labels = _appLabels
    }
}

# A Deployment at zero replicas is Available, so replicas are read first.
_servingFor = lambda deployment: any -> any {
    _replicas = deployment?.spec?.replicas or 0
    {status = "False", reason = "Stopped", message = "No pod runs. A request through the gateway starts one."} if _replicas == 0 else ({status = "True", reason = "Available", message = "The model answers requests."} if _hasCondition(deployment?.status?.conditions, "Available") else {status = "False", reason = "Starting", message = "A pod is starting or loading the model."})
}

# --- vLLM arguments ---------------------------------------------------------------------
_modelArgs = ["--model", "/models/base", "--served-model-name", _name, "--max-model-len", str(_default(oxr.spec.model?.contextWindow, 4096)), "--max-num-seqs", str(_maxNumSeqs), "--gpu-memory-utilization", "0.92"]
_kvOffloadArgs = ["--kv-offloading-size", str(_default(oxr.spec?.cache?.kvOffload?.sizeGB, 16))] if oxr.spec?.cache?.kvOffload?.enabled else []
_toolCallArgs = ["--enable-auto-tool-choice", "--tool-call-parser", oxr.spec.model.toolCallParser] if oxr.spec.model?.toolCallParser else []
_reasoningArgs = ["--reasoning-parser", oxr.spec.model.reasoningParser] if oxr.spec.model?.reasoningParser else []
_loraArgs = (["--enable-lora", "--max-loras", str(len(_loraAdapters)), "--max-lora-rank", "64", "--lora-modules"] + [a.name + "=/models/loras/" + a.name for a in _loraAdapters]) if _loraAdapters else []
_managedVllmArgs = _modelArgs + _kvOffloadArgs + _toolCallArgs + _reasoningArgs + _loraArgs
_engineArgs = oxr.spec?.engineArgs or []

# --- Pod --------------------------------------------------------------------------------
_gpuResource = {"nvidia.com/gpu" = str(_gpuCount)}
# Sized to fit g6.xlarge and g2-standard-4 (4 vCPU, 16 GiB RAM) with kubelet/daemonset headroom.
_resources = {
    requests = (oxr.spec?.resources?.requests or {cpu = "2", memory = "10Gi"}) | _gpuResource
    limits = (oxr.spec?.resources?.limits or {cpu = "4", memory = "13Gi"}) | _gpuResource
}

_weightVolumes = [{name = "base", image = {reference = oxr.spec.model.image, pullPolicy = "IfNotPresent"}}] + [{name = "lora-" + str(i), image = {reference = a.image, pullPolicy = "IfNotPresent"}} for i, a in _loraAdapters]
_weightMounts = [{name = "base", mountPath = "/models/base", readOnly = True}] + [{name = "lora-" + str(i), mountPath = "/models/loras/" + a.name, readOnly = True} for i, a in _loraAdapters]

_probe = lambda settings: any, initialDelay: int, period: int, timeout: int, failures: int -> any {
    {
        httpGet = {path = "/health", port = "http"}
        initialDelaySeconds = _default(settings?.initialDelaySeconds, initialDelay)
        periodSeconds = _default(settings?.periodSeconds, period)
        timeoutSeconds = _default(settings?.timeoutSeconds, timeout)
        failureThreshold = _default(settings?.failureThreshold, failures)
    }
}

_serviceAccount = {
    apiVersion = "v1"
    kind = "ServiceAccount"
    metadata = _metadata(_name, "serviceaccount", _observed("serviceaccount") != None)
    automountServiceAccountToken = False
}

_deployment = {
    apiVersion = "apps/v1"
    kind = "Deployment"
    # Ready once it exists: a stopped model is healthy. The Serving condition reports the pod.
    metadata = _metadata(_name, "deployment", _observed("deployment") != None)
    spec = {
        # No `replicas`: KEDA owns it.
        selector = {matchLabels = _appLabels}
        # The old pod must release its GPU before the new one can be scheduled.
        strategy = {type = "Recreate"}
        template = {
            metadata = {labels = _appLabels}
            spec = {
                serviceAccountName = _name
                automountServiceAccountToken = False
                nodeSelector = {"cloud.google.com/compute-class" = _GPU_POOL} if _cloud == "gcp" else {"karpenter.sh/nodepool" = _GPU_POOL}
                tolerations = [{key = "nvidia.com/gpu", operator = "Exists", effect = "NoSchedule"}]
                # GKE has no `nvidia` RuntimeClass and rejects a pod that names one.
                if _cloud != "gcp":
                    runtimeClassName = "nvidia"
                terminationGracePeriodSeconds = 60
                securityContext = {seccompProfile = {type = "RuntimeDefault"}, runAsNonRoot = True, runAsUser = 1001, fsGroup = 1001}
                volumes = _weightVolumes + [{name = "cache", emptyDir = {}}, {name = "tmp", emptyDir = {}}, {name = "shm", emptyDir = {medium = "Memory", sizeLimit = "8Gi"}}]
                containers = [{
                    name = "vllm"
                    image = _VLLM_IMAGE
                    args = _managedVllmArgs + _engineArgs
                    securityContext = {allowPrivilegeEscalation = False, readOnlyRootFilesystem = True, runAsNonRoot = True, capabilities = {drop = ["ALL"]}}
                    env = [
                        {name = "HF_HUB_OFFLINE", value = "1"}
                        {name = "TRANSFORMERS_OFFLINE", value = "1"}
                        {name = "HF_HOME", value = "/cache/huggingface"}
                        {name = "XDG_CACHE_HOME", value = "/cache"}
                        {name = "HOME", value = "/tmp"}
                        # The image has no passwd entry for uid 1001; vLLM reads $USER first.
                        {name = "USER", value = "vllm"}
                    ]
                    ports = [{containerPort = _VLLM_PORT, name = "http", protocol = "TCP"}]
                    resources = _resources
                    volumeMounts = _weightMounts + [{name = "cache", mountPath = "/cache"}, {name = "tmp", mountPath = "/tmp"}, {name = "shm", mountPath = "/dev/shm"}]
                    livenessProbe = _probe(oxr.spec?.healthProbes?.liveness, 60, 30, 10, 3)
                    readinessProbe = _probe(oxr.spec?.healthProbes?.readiness, 30, 10, 5, 3)
                    # 15 minutes to load and compile. The image pull is not counted.
                    startupProbe = _probe({}, 0, 10, 5, 90)
                }]
            }
        }
    }
}

_service = {
    apiVersion = "v1"
    kind = "Service"
    metadata = _metadata(_name, "service", _observed("service")?.spec?.clusterIP != None)
    spec = {
        type = "ClusterIP"
        selector = _appLabels
        ports = [{name = "http", port = _VLLM_PORT, targetPort = "http", protocol = "TCP"}]
    }
}

# --- Start and stop ---------------------------------------------------------------------

# Standalone agentgateway 1.8.1 emits `/<namespace>:model:<name>:<idx>`, while the controller
# may emit `<namespace>/<name>/...`. Match both; Task 6 Step 5 verifies the exact shape in
# `build/backend-label.json`.
_gatewayBackends = [_name, _name + "-base", _name + "-completions"] + [a.name for a in _loraAdapters]
_wakeQuery = "sum(increase(agentgateway_requests_total{backend=~\"(/?" + _namespace + "[:/](model:)?)(" + "|".join(_gatewayBackends) + ")([/:].*)?\"}[2m]))"
_busyQuery = "sum(vllm:num_requests_running{model_name=\"" + _name + "\"}) + sum(vllm:num_requests_waiting{model_name=\"" + _name + "\"})"

_prometheusTrigger = lambda query: str, threshold: str -> any {
    {
        type = "prometheus"
        metadata = {serverAddress = _PROMETHEUS, query = query, threshold = threshold, activationThreshold = "0"}
    }
}

_scaledObject = {
    apiVersion = "keda.sh/v1alpha1"
    kind = "ScaledObject"
    metadata = _metadata(_name, "scaledobject", _hasCondition(_observed("scaledobject")?.status?.conditions, "Ready"))
    spec = {
        scaleTargetRef = {apiVersion = "apps/v1", kind = "Deployment", name = _name}
        minReplicaCount = _minReplicas
        maxReplicaCount = _maxReplicas
        pollingInterval = 15
        cooldownPeriod = _idleSeconds
        # The wake threshold is out of reach on purpose: it starts the first pod, and only
        # the busy trigger adds more.
        triggers = [_prometheusTrigger(_wakeQuery, "1000000"), _prometheusTrigger(_busyQuery, str(_maxNumSeqs))]
    }
}

_items = [_serviceAccount, _deployment, _service, _scaledObject]

# --- Gateway ----------------------------------------------------------------------------
_gatewayParent = [{group = "gateway.networking.k8s.io", kind = "Gateway", name = _GATEWAY, namespace = _GATEWAY_NAMESPACE}]
# Declare Completions only: agentgateway translates /v1/messages and /v1/responses for vLLM.
_vllmProvider = {
    backendRef = {group = "", kind = "Service", name = _name, port = _VLLM_PORT}
    formats = [{type = "Completions"}]
}
_model = lambda name: str, suffix: str, spec: any -> any {
    {
        apiVersion = "agentgateway.dev/v1alpha1"
        kind = "AgentgatewayModel"
        metadata = _metadata(name, suffix, _accepted(_observed(suffix)))
        spec = {parentRefs = _gatewayParent} | spec
    }
}
_concrete = {provider = "Custom", custom = _vllmProvider}

if _gatewayEnabled:
    # With canaries, the public name is a weighted model over the internal base model.
    _baseModels = [
        _model(_name, "model", {
            virtualModel = {
                weighted = {
                    targets = [{modelRef = {name = _name + "-base"}, model = _name, weight = 100 - sum([c.weightPercent for c in _canaries], 0)}] + [{modelRef = {name = c.adapter}, model = c.adapter, weight = c.weightPercent} for c in _canaries]
                }
            }
        })
        _model(_name + "-base", "model-base", _concrete | {match = {model = _name}, visibility = "Internal"})
    ] if _canaries else [_model(_name, "model", _concrete)]
    _items += _baseModels
    _adapterModels = [_model(a.name, "model-lora-" + str(i), _concrete) for i, a in _loraAdapters]
    _items += _adapterModels

# agentgateway's model list has no /v1/completions endpoint, so autocomplete gets a route.
# The path carries no model name: one claim per gateway can set `completions`.
if _completionsEnabled:
    _completions = [
        {
            apiVersion = "agentgateway.dev/v1alpha1"
            kind = "AgentgatewayBackend"
            metadata = _metadata(_name + "-completions", "completions-backend", _hasCondition(_observed("completions-backend")?.status?.conditions, "Accepted"))
            spec = {
                ai = {
                    provider = {custom = _vllmProvider | {model = _name}}
                }
                policies = {
                    ai = {
                        routes = {"/v1/completions" = "Detect"}
                    }
                }
            }
        }
        {
            apiVersion = "gateway.networking.k8s.io/v1"
            kind = "HTTPRoute"
            metadata = _metadata(_name + "-completions", "completions-route", _accepted(_observed("completions-route")))
            spec = {
                parentRefs = _gatewayParent
                rules = [{
                    matches = [{
                        path = {type = "Exact", value = "/v1/completions"}
                    }]
                    backendRefs = [{group = "agentgateway.dev", kind = "AgentgatewayBackend", name = _name + "-completions"}]
                }]
            }
        }
    ]
    _items += _completions

# --- Network policy ---------------------------------------------------------------------
_vllmPort = [{ports = [{port = str(_VLLM_PORT), protocol = "TCP"}]}]
_gatewayIngress = [{
    fromEndpoints = [{
        matchLabels = {"io.kubernetes.pod.namespace" = _GATEWAY_NAMESPACE, "gateway.networking.k8s.io/gateway-name" = _GATEWAY}
    }]
    toPorts = _vllmPort
}]
_metricsIngress = [{
    fromEndpoints = [{
        matchLabels = {"io.kubernetes.pod.namespace" = "observability", "app.kubernetes.io/name" = "vmagent"}
    }]
    toPorts = _vllmPort
}]
_dnsEgress = [{
    toEndpoints = [{
        matchLabels = {"io.kubernetes.pod.namespace" = "kube-system", "k8s-app" = "kube-dns"}
    }]
    toPorts = [{
        ports = [{port = "53", protocol = "UDP"}, {port = "53", protocol = "TCP"}]
        rules = {
            dns = [{matchPattern = "*"}]
        }
    }]
}]
_networkPolicy = {
    apiVersion = "cilium.io/v2"
    kind = "CiliumNetworkPolicy"
    metadata = _metadata(_name, "cilium-netpol", True)
    spec = {
        endpointSelector = {matchLabels = _appLabels}
        # A claim adds peers; it cannot remove the gateway or the metrics scrape.
        ingress = _gatewayIngress + _metricsIngress + (oxr.spec?.networkPolicies?.ingress or [])
        egress = _dnsEgress + (oxr.spec?.networkPolicies?.egress or [])
    }
}

# --- Observability ----------------------------------------------------------------------
_vmServiceScrape = {
    apiVersion = "operator.victoriametrics.com/v1beta1"
    kind = "VMServiceScrape"
    metadata = _metadata(_name, "vmservicescrape", _applied(_observed("vmservicescrape")))
    spec = {
        selector = {matchLabels = _appLabels}
        endpoints = [{port = "http", path = "/metrics", interval = oxr.spec?.observability?.metrics?.interval or "30s", scrapeTimeout = "10s"}]
    }
}

# The claim stays Ready when its pod cannot start, so an alert has to say it.
_defaultRules = [
    {
        alert = "InferenceServiceNotStarting"
        expr = "kube_deployment_status_replicas_unavailable{namespace=\"" + _namespace + "\",deployment=\"" + _name + "\"} > 0"
        "for" = "20m"
        labels = {severity = "warning", model = _name}
        annotations = {summary = _name + " has not started", description = "A pod of " + _name + " was asked for 20 minutes ago and is not available."}
    }
    {
        alert = "InferenceServiceErrorRateHigh"
        # vLLM counts a failed request as finished_reason="abort".
        expr = "sum(rate(vllm:request_success_total{model_name=\"" + _name + "\",finished_reason=\"abort\"}[10m])) / sum(rate(vllm:request_success_total{model_name=\"" + _name + "\"}[10m])) > 0.05"
        "for" = "10m"
        labels = {severity = "critical", model = _name}
        annotations = {summary = "Abort rate above 5% on " + _name, description = "More than 5% of requests to " + _name + " were aborted over 10 minutes."}
    }
]
_vmRule = {
    apiVersion = "operator.victoriametrics.com/v1beta1"
    kind = "VMRule"
    metadata = _metadata(_name, "vmrule", _applied(_observed("vmrule")))
    spec = {
        groups = oxr.spec?.observability?.alertingRules?.groups or [{name = _name + "-slo", rules = _defaultRules}]
    }
}

# --- Status -----------------------------------------------------------------------------
_canaryWeight = {c.adapter: c.weightPercent for c in _canaries}
_servedModels = [{name = _name, kind = "base"}] + [{name = a.name, kind = "adapter", **({canaryWeightPercent = _canaryWeight[a.name]} if a.name in _canaryWeight else {})} for a in _loraAdapters]
_status = {
    **option("params").dxr
    status: {
        servedModels = _servedModels
        servedModelsSummary = ",".join([m.name for m in _servedModels])
        **({modelEndpoint = "https://llm." + _privateDomain + "/v1"} if _gatewayEnabled else {})
    }
}
_conditions = {
    apiVersion = "meta.krm.kcl.dev/v1alpha1"
    kind = "Conditions"
    conditions = [{
        target = "Composite"
        force = True
        condition = {type = "Serving"} | _servingFor(_observed("deployment"))
    }]
}

_items += [_networkPolicy, _vmServiceScrape, _vmRule, _status, _conditions]

items = _items
```

Three choices to know when reviewing:

- **Ready.** The Deployment is ready once it exists. `Synced` is Crossplane's own condition and a composition cannot set it; the module adds `Serving` only.
- **Autocomplete.** agentgateway's model list does not route `/v1/completions`, and a route matches a path, not the model in the body. So one claim per gateway can set `completions`.
- **Adapters stay public.** With canaries, only the base model becomes internal, so a client can still ask for an adapter by name.

- [ ] **Step 5: verify**

Run: `(cd apis/inferenceservice/kcl && kcl fmt . && kcl test . -Y settings-example.yaml | tail -1) && task generate && python3 scripts/render_check.py --write; task check`
Expected: `PASS: 18/18`, `25/25 match`, and `Valid: 149, Invalid: 0` for the composed resources. The hosted catalogue already has the `agentgateway.dev` schemas, so nothing is vendored.

- [ ] **Step 6: commit**

```bash
git add -A apis/inferenceservice examples tests/golden
git commit -m "feat(inferenceservice)!: weights from an image, scale from zero, agentgateway routes"
```

### Task 9: run the proof on what the composition renders

**Files:** Create `tests/scale-to-zero/{claim.yaml,prepare.py}`. Delete `tests/scale-to-zero/objects.yaml`. Modify `run.sh`.

- [ ] **Step 1: write `claim.yaml`**

```yaml
# run.sh sets the image: any small one stands in for the weights.
apiVersion: cloud.ogenki.io/v1alpha1
kind: InferenceService
metadata:
  name: xplane-proof
  namespace: llm
spec:
  model:
    image: WEIGHTS_IMAGE
    maxNumSeqs: 8
  scaling:
    minReplicas: 0
    maxReplicas: 1
    # Below the XRD minimum (300) for fast local proof runs; patched to 300 in Step 4.
    idleSeconds: 60
  gateway:
    enabled: true
    completions: true
```

- [ ] **Step 2: write `prepare.py`**

```python
"""Turn `crossplane render` output on stdin into objects a cluster without GPU or operators accepts.

Everything the proof is about (ScaledObject, models, Service, image volumes, pod security) is
applied exactly as rendered. Only the vLLM process and its node requirements are replaced.
"""
import sys

import yaml

KEEP = {"Deployment", "Service", "ServiceAccount", "ScaledObject", "AgentgatewayModel",
        "AgentgatewayBackend", "HTTPRoute"}
PYTHON = "docker.io/library/python:3.13-alpine"

out = []
for doc in yaml.safe_load_all(sys.stdin):
    if not doc or doc["kind"] not in KEEP:
        continue
    doc["metadata"].pop("ownerReferences", None)
    if doc["kind"] == "Deployment":
        pod = doc["spec"]["template"]["spec"]
        for field in ("nodeSelector", "tolerations", "runtimeClassName"):
            pod.pop(field, None)
        pod["volumes"].append({"name": "fake", "configMap": {"name": "fake-vllm"}})
        vllm = pod["containers"][0]
        vllm.update(image=PYTHON, command=["python3", "/fake/fake_vllm.py"],
                    resources={"requests": {"cpu": "50m", "memory": "64Mi"}, "limits": {"memory": "128Mi"}})
        vllm.pop("args")
        vllm["volumeMounts"].append({"name": "fake", "mountPath": "/fake", "readOnly": True})
    out.append(doc)
yaml.safe_dump_all(out, sys.stdout, sort_keys=False)
```

- [ ] **Step 3: run it on the same cluster**

```bash
kubectl --context k3d-scale-to-zero -n llm delete -f build/proof.yaml
git rm tests/scale-to-zero/objects.yaml
tests/scale-to-zero/run.sh objects && tests/scale-to-zero/run.sh test
```

Expected: `PASS`. Then reduce `objects()` in `run.sh` to its `else` branch: the composition is now the only source.

Also render `examples/inferenceservice-complete.yaml` (which exercises `gateway.canaries`), apply its `Service` and `AgentgatewayModel` objects (`Internal` concrete model with `match.model: xplane-coder`, adapter model, and `Public` weighted `virtualModel`) to the same k3d cluster, verify `Accepted=True` on every `AgentgatewayModel` against the real agentgateway controller, and delete them.

- [ ] **Step 4: check admission with a real API server.** This also proves the CEL rules fit the server's cost budget.

```bash
task crds
kubectl --context k3d-scale-to-zero apply --server-side -f build/xrd-crds.yaml
try() { kubectl --context k3d-scale-to-zero apply --dry-run=server -f - 2>&1; }
claim() { sed 's/idleSeconds: 60/idleSeconds: 300/' build/proof-claim.yaml; }
claim | sed 's/@sha256:.*/:1.37/' | try
claim | sed 's/^  gateway:/  engineArgs: ["--trust_remote_code"]\n&/' | try
claim | sed 's/^  gateway:/  engineArgs: ["--trust-remote-code"]\n&/' | try
claim | try
```

Expected, in order: refused on the image pattern; refused, `in lower case with dashes`; refused, `composition manages or forbids`; `created (server dry run)`.

- [ ] **Step 5: commit**

```bash
git add -A tests/scale-to-zero
git commit -m "test(inferenceservice): run the scale-to-zero proof on the rendered objects"
```

### Task 10: check the vLLM image against both GPU drivers

vLLM v0.35.0 ships CUDA 13.2.1. Its image accepts a driver of branch 535, 570, 580 or 590, or any driver that reports CUDA 13.2 or later.

- [ ] **Step 1: confirm the digest still matches the tag**

```bash
docker buildx imagetools inspect vllm/vllm-openai:v0.35.0 --format '{{.Manifest.Digest}}'
```

Expected: `sha256:626d4b152473e627bf5e90e91e4e37a654e9e3701c27926e89acec55a6cc3c56`.

- [ ] **Step 2: AWS, on paper.** Bottlerocket's `aws-k8s-1.37-nvidia` variant uses kernel 6.18, whose driver packages are 580.196.11, 595.112.13 and 620.70.10 (read on 2026-12-25). All three are accepted. Check that the list still holds:

```bash
gh api repos/bottlerocket-os/bottlerocket-kernel-kit/contents/packages --jq '.[].name' | grep 'kmod-6.18-nvidia'
```

- [ ] **Step 3: both clouds, in the live session of spec 4.** GKE picks its driver from the node version, so only a node can tell:

```bash
kubectl debug node/<gpu node> -it --image=busybox:1.37 -- cat /proc/driver/nvidia/version
```

Expected: branch 535, 570, 580 or 590, or a version of at least 595. Anything else blocks the vLLM upgrade on that cloud: ask for a newer driver in the ComputeClass, and do not go back to v0.25.0 without asking the owner.

### Task 11: clean up, document, release

**Files:** Modify `scripts/assemble.sh:43`, `scripts/capture_golden.py:29`, `scripts/render_check.py:4-6`, `packages/{aws,gcp}/crossplane.yaml`, `README.md:30`. Replace `apis/inferenceservice/kcl/README.md`. Delete `tests/crds/aigateway.envoyproxy.io_aiservicebackends.yaml`.

- [ ] **Step 1: remove the leftovers**

```bash
sed -i '/inferenceservice-endpointpicker/d' scripts/assemble.sh scripts/capture_golden.py
git rm tests/crds/aigateway.envoyproxy.io_aiservicebackends.yaml
sed -i 's/version: ">=v0.9.8"/version: ">=v0.10.0"/' packages/aws/crossplane.yaml packages/gcp/crossplane.yaml
sed -i 's/vLLM, KEDA autoscaling, Envoy AI Gateway routes/vLLM from a weights image, started on request, published on agentgateway/' README.md
```

The two packages need the new XRD: with an older `core`, Crossplane refuses every claim and does not name the cause. In `scripts/render_check.py`, end the docstring's sentence at `be silently untested.` In `packages/gcp/crossplane.yaml`, the description of InferenceService becomes `InferenceService, on GKE GPU nodes.`

- [ ] **Step 2: replace the module's README**

````markdown
# InferenceService

One claim runs one vLLM model on a GPU node, publishes it on the `ai-gateway`, and stops it when
nobody uses it. `examples/inferenceservice-basic.yaml` is the smallest claim and
`examples/inferenceservice-complete.yaml` shows every field; the XRD describes each one.

## Weights

`model.image` and `loraAdapters[].image` are container images with the files at their root, by digest.
They mount read-only at `/models/base` and `/models/loras/<name>`. The pod has no Secret, no API token
and no network access except DNS, and runs with the Hugging Face libraries offline.

## Start and stop

With `scaling.minReplicas: 0` the model is stopped until a request arrives. That request gets a 503 at
once and starts the pod; the client retries. The pod stops `idleSeconds` after the last request.

```bash
kubectl -n llm annotate scaledobject/<claim> autoscaling.keda.sh/paused-replicas=1               # keep it on
kubectl -n llm annotate --overwrite scaledobject/<claim> autoscaling.keda.sh/paused-replicas=0   # keep it off
kubectl -n llm annotate scaledobject/<claim> autoscaling.keda.sh/paused-replicas-                # automatic
```

- Creating a claim starts one pod for a few seconds, until KEDA sets the replicas to zero.
- Ten or more first requests within one 30 s scrape, on a gateway that never served this model, are
  not seen as an increase. The next request starts the model.
- If the metrics store loses its data, a model with fewer than ten requests on record may start once.

## Status

`Ready` means the objects were accepted, so a stopped model is Ready. `Serving` says whether it
answers: reason `Stopped`, `Starting` or `Available`. The alert `InferenceServiceNotStarting` fires
when a requested pod is not available after 20 minutes.

## Engine flags

`engineArgs` adds vLLM flags as `--flag` or `--flag=value`. The XRD refuses the flags this module sets
and those that would run code from the weights or read another configuration file.

## Tests

`kcl test . -Y settings-example.yaml` here, `task check` at the root, and `tests/scale-to-zero/run.sh`
for start and stop on a local cluster.
````

- [ ] **Step 3: final check**

```bash
task check && task build && ./scripts/check_packages.sh
grep -rniE 'endpointpicker|semantic.router|aigateway|envoy|runai|hf-token|preload' apis/inferenceservice examples/inferenceservice-* && echo LEFTOVER
wc -l apis/inferenceservice/kcl/main.k
```

Expected: exit 0, `all packages are self-contained`, no `LEFTOVER`, and 374 lines against 1,310 (SC5).

- [ ] **Step 4: commit**

```bash
git add -A
git commit -m "docs(inferenceservice): describe the image-based API"
```

- [ ] **Step 5 (Owner): release.** `git tag v0.10.0 && git push origin v0.10.0`. This breaks every existing claim. The pins in `cloud-native-ref` move only with the new claims in `ai-native-ref` (spec 4) and after the Gateway of spec 3 exists, in one session. On a running cluster Crossplane then deletes the preload Job, the Envoy routes and the old ExternalSecrets by itself. The shared weights volume is not its object and stays until the owner deletes it.

---

## Coverage of the spec

| Spec | Task |
|---|---|
| F1, function drift, SC1 | 1, 2 |
| F2, F3, quantization | 3 |
| F4, F6 | 4 |
| SC2: each 1a test fails on v0.9.32 | 1 to 4, step "see them fail" |
| API, weights, SC3 | 7, 8 |
| Start and stop, SC4 | 6, 8, 9 |
| Status, gateway objects, network policy | 8 |
| vLLM v0.35.0, drivers | 10 |
| SC5, docs | 11 |

**Only a live session can show:** the driver on GKE, an image volume on Bottlerocket's NVIDIA variant, the real start time behind the 15-minute probe, and whether a refused API key moves the wake counter. Spec 3's local proof answers the last one.
