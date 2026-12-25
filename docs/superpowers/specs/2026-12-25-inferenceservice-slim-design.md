# InferenceService: fix, slim, scale to zero: design

**Date:** 2026-12-25 · **Status:** design approved in session, spec for review · **Overview:** [self-hosted serving](2026-12-25-self-hosted-serving-overview.md) · **Plan:** [plan](../plans/2026-12-25-inferenceservice-slim-plan.md) · **Scope:** `Smana/crossplane-configuration`: `apis/inferenceservice/`, `functions.yaml`, `examples/`, `tests/`

## Conclusion

Two releases. **1a** fixes the confirmed bugs without changing the API, so the current stack works. **1b** breaks `v1alpha1` in place: weights come from an image, the model scales from zero on a gateway metric, and the fields nothing uses are gone.

## Release 1a: bug fixes, no API change

| Fix | Change | Test |
|---|---|---|
| F1, download command | Write the script as one literal with placeholders: function-kcl v0.13.3 drops spaces and newlines at the edges of a literal | Goldens rendered with the host's function versions |
| Function drift | `functions.yaml` pins exactly what the host runs: function-kcl v0.13.3, auto-ready v0.7.5, environment-configs v0.9.3. A CI check compares it with the host's `infrastructure/base/crossplane/functions/functions.yaml` | The check fails on today's pins |
| F2, zero replicas | Defaults apply only when the field is unset, never through `or` on a number | A claim with `minReplicas: 0` renders 0. In 1a nothing starts that model again, because every trigger reads vLLM's own metrics; the field's description says so. 1b adds the wake-up |
| F3, KV offload | `--kv-offloading-size <GiB>` replaces `--cpu-offload-gb` | Argument assertion |
| F4, autoscaling | The running and cache triggers set `metricType: Value` | Trigger assertion |
| Quantization | `fp8` in a claim renders `fp8_per_tensor`, which v0.25.0 already accepts; `fp8` is deprecated | Argument assertion |
| F6, tokens | `automountServiceAccountToken: false` and no `envFrom` Secret on the serving pod; the preload Job keeps the Hugging Face token | Rendered pod assertion |

On GCP the token automount stays on in 1a, because weights are read through Cloud Storage FUSE with the pod's identity. 1b removes that need, and the token with it.

Open pull request #75 changes the same files. It merges first, or 1a is rebased on it.

## Release 1b: the slim API

```yaml
apiVersion: cloud.ogenki.io/v1alpha1
kind: InferenceService
metadata:
  name: xplane-example
  namespace: llm
spec:
  model:
    image: registry.example/xplane-models/example@sha256:…   # required, digest only
    contextWindow: 32768
    maxNumSeqs: 8
    toolCallParser: hermes        # optional
    reasoningParser: qwen3        # optional
  gpu:
    count: 1
  scaling:
    minReplicas: 0
    maxReplicas: 1
    idleSeconds: 1800
  gateway:
    enabled: true
    completions: false            # true adds the /v1/completions route (autocomplete)
```

| Kept | Removed | Why removed |
|---|---|---|
| `engineArgs`, `resources`, `healthProbes`, `networkPolicies`, `observability` | `model.repository`, `revision`, `preload`, `streaming`, `weightsFileSystem` | The image carries the weights (spec 2) |
| `loraAdapters[].name`, now with `image` | `model.quantization` | Checkpoints are quantized before packaging; vLLM reads their config |
| `gateway.canaries` | `gateway.endpointPicker` | Upstream chart unmaintained, no claim uses it |
| `cache.kvOffload` | `cache.prefixCache` | On by default in vLLM |
| | `routing`, `gpu.minVRAM` | Nothing reads them |
| | `route` | It publishes vLLM without going through the gateway's authentication |
| | `envFromSecrets`, `externalSecrets` | The serving pod needs no secret |
| | `scaling.runningRatioThreshold`, `cacheUtilizationThreshold`, `queueLengthThreshold`, `pollingIntervalSeconds`, `cooldownSeconds` | Replaced by the two triggers below and `idleSeconds` |
| | `securityContext` | The restricted context is not optional |

**Why break in place.** Crossplane does not convert between XRD versions, so a second version could not carry a different shape. The API is alpha, `ai-native-ref` is its only known consumer, and no cluster was running at the time of writing.

### Weights

- The image's root holds the model files. It mounts read-only at `/models/base`; each adapter mounts at `/models/loras/<name>`.
- The XRD refuses a reference without `@sha256:`.
- The pod runs with a read-only root filesystem, non-root, all capabilities dropped. Writable paths are `emptyDir`s for the cache, `/tmp` and shared memory.
- The composition always adds the offline variables (`HF_HUB_OFFLINE=1`, `TRANSFORMERS_OFFLINE=1`), and the `engineArgs` rule also refuses `--trust-remote-code`, `--code-revision` and every flag the composition manages.

### Start and stop

| KEDA trigger | Query | Role |
|---|---|---|
| Wake | Requests in the last 2 minutes on `agentgateway_requests_total` whose `backend` is this model | Starts the pod from zero |
| Busy | `vllm:num_requests_running + vllm:num_requests_waiting` for this model | Keeps it up during a long answer, and scales out when `maxReplicas` is above 1 |

- `cooldownPeriod` is `idleSeconds`. KEDA stops the pod that long after both triggers go quiet.
- Force on: annotate the ScaledObject with `autoscaling.keda.sh/paused-replicas: "1"`. Force off: `"0"`. Remove it to return to automatic. The composition must not revert that annotation.
- Creating a claim may start a pod for a few seconds, until KEDA sets the replicas to zero.
- A request while the model is off gets an immediate 503. No retry is configured at the gateway.
- **To prove first:** the counter's series appears only with the first request, and an increase over a brand-new series can read as zero. The plan tests the exact query on VictoriaMetrics in a local cluster. If no query works reliably, the fallback is a manual start with automatic stop (S4 is then revisited with the owner).
- The startup probe allows 15 minutes, because the image pull is not included but loading and compilation are. `startupProbe` is not exposed per-claim, so lowering it after Spec 4's measurements is a follow-up composition bump (`v0.10.1`).

### Status

Crossplane already reports `Synced`. The composition adds one condition, `Serving`, with reason `Stopped`, `Starting` or `Available`. A model at zero replicas is healthy: the claim is `Ready` when its objects are accepted, not when a pod runs. Without this, a stopped model would fail every Flux health check. Since a claim now stays `Ready` when its pod cannot start, an alert fires after 20 minutes of trying.

### Gateway objects

With `gateway.enabled`, the composition renders `agentgateway.dev/v1alpha1` objects in the claim's namespace, attached to Gateway `ai-gateway` in namespace `ai-gateway` (spec 3):

- One `AgentgatewayModel` with `provider: Custom`, `custom.backendRef` on the vLLM Service, with format `Completions` (agentgateway translates `/v1/messages` and `/v1/responses`).
- One `AgentgatewayModel` per adapter. With canaries, a public weighted virtual model carries the claim's name and points at internal concrete models.
- With `completions: true`, one `HTTPRoute` for `/v1/completions` and the `AgentgatewayBackend` it needs. The path carries no model name, so only one claim per gateway can enable it. Spec 3's listener therefore admits both `AgentgatewayModel` and `HTTPRoute`.

### Network policy

- Ingress to vLLM: the `ai-gateway` proxies and vmagent only. A claim can add peers through `networkPolicies.ingress`; that is how an operator would let another gateway in.
- Egress: DNS only on both clouds. The kubelet pulls the image, so the pod needs neither cloud metadata nor object storage.

## Versions

vLLM v0.35.0 pinned by digest, after the plan checks the image's CUDA version against the L4 driver of both node images.

## Success criteria

| # | Criterion |
|---|---|
| SC1 | `task check` passes with the host's function versions, and fails if they drift |
| SC2 | Every bug in the 1a table has a test that fails on `v0.9.32` |
| SC3 | The rendered serving pod holds no Secret, no API token and no writable weights |
| SC4 | On a local cluster, one request to a stopped model starts it, and it stops after `idleSeconds` |
| SC5 | The rendered InferenceService module is materially smaller than today's 1,310 lines, with no comment explaining a removed feature |

## Not in this spec

Building the images (spec 2), the Gateway itself (spec 3), claims and node pools (spec 4).
