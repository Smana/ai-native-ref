---
title: The InferenceService claim
aliases:
  - /docs/platform/ai-platform/serving/inference-service/
weight: 20
description: One model, one YAML file — the v0.10.0 InferenceService API, what it renders, every field it accepts, validation rules, and status conditions.
lastVerified: 2026-12-26
diataxis: reference
---

One `InferenceService` claim (`cloud.ogenki.io/v1alpha1`, namespaced) runs one
vLLM model on a GPU node, publishes it on `ai-gateway`, and stops it when idle.
This reference matches the `InferenceService` XRD in
`crossplane-configuration` `v0.10.0` (`apis/inferenceservice/definition.yaml`).

For runtime state, see the [status page]({{< relref "/docs/status.md#experimental" >}}).
For gateway design and scale-to-zero rationale, see
[ADR-0066]({{< relref "/docs/decisions/0066-one-gateway-technology-for-serving-and-agents.md" >}})
and [ADR-0067]({{< relref "/docs/decisions/0067-scale-to-zero-on-gateway-metric-without-fallback.md" >}}).

## Contents

- [Minimal claim](#minimal-claim)
- [Complete claim](#complete-claim)
- [What one claim renders](#what-one-claim-renders)
- [Field reference](#field-reference)
  - [`spec.model` (required)](#specmodel--required)
  - [`spec.engineArgs`](#specengineargs)
  - [`spec.gpu`](#specgpu)
  - [`spec.scaling`](#specscaling)
  - [`spec.cache`](#speccache)
  - [`spec.loraAdapters[]`](#specloraadapters)
  - [`spec.gateway`](#specgateway)
  - [`spec.resources`](#specresources)
  - [`spec.healthProbes`](#spechealthprobes)
  - [`spec.networkPolicies`](#specnetworkpolicies)
  - [`spec.observability`](#specobservability)
- [Validation rules](#validation-rules)
- [Status and conditions](#status-and-conditions)
- [Adding a model](#adding-a-model)

## Minimal claim

The smallest valid claim mounts a digest-pinned model image, uses default
scale-to-zero (`minReplicas: 0`, `idleSeconds: 1800`), and publishes the model
on `ai-gateway`:

```yaml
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

## Complete claim

Every accepted field in `v0.10.0`:

```yaml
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

## What one claim renders

- A vLLM `Deployment` scheduled onto the GPU node pool, with read-only image
  volumes mounted at `/models/base` and `/models/loras/<name>`.
- A `Service` targeting port `8000`.
- A KEDA `ScaledObject` triggered by `agentgateway_requests_total` (wake from
  zero) and vLLM running/waiting request counts (keep warm and scale out).
- A default-deny `CiliumNetworkPolicy` permitting ingress from `ai-gateway`
  proxies and `vmagent`, and DNS egress only.
- A `VMServiceScrape` and default `VMRule` (including
  `InferenceServiceNotStarting`, firing after 20 minutes).
- When `gateway.enabled` is `true`, `AgentgatewayModel` objects attached to
  `Gateway/ai-gateway` (plus one `HTTPRoute` and `AgentgatewayBackend` when
  `gateway.completions` is `true`).

The serving pod carries no Secret, no API token, and no writable weights
volume. It runs non-root with a read-only root filesystem, all capabilities
dropped, and Hugging Face libraries forced offline (`HF_HUB_OFFLINE=1`,
`TRANSFORMERS_OFFLINE=1`).

## Field reference

### `spec.model` — required

| Field | Type | Default / Bounds | Description |
|---|---|---|---|
| `image` | string (required) | max 512 chars, digest only | Container image holding weights at its root, mounted read-only at `/models/base` |
| `contextWindow` | integer | `4096`, min `1024` | Longest prompt plus answer in tokens (`--max-model-len`) |
| `maxNumSeqs` | integer | `64`, min `1` | Concurrent requests per pod (`--max-num-seqs`); also the scale-out threshold |
| `toolCallParser` | string | optional, max 63 chars | vLLM tool-call parser, such as `hermes` or `gemma4` |
| `reasoningParser` | string | optional, max 63 chars | vLLM reasoning parser, such as `qwen3` or `gemma4` |

`image` must match `^[a-z0-9.:-]+/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$`. Tags
without a digest are rejected.

### `spec.engineArgs`

Array of extra vLLM flags (max `16` items, each max `256` characters), appended
after composition-managed flags. Every entry must be one lowercase token with
dashes, formatted as `--flag` or `--flag=value`.

The XRD rejects flags the composition manages or forbids for safety:

- Identity and loading: `--model`, `--served-model-name`, `--revision`,
  `--code-revision`, `--tokenizer`, `--tokenizer-revision`,
  `--trust-remote-code`, `--config`, `--download-dir`, `--load-format`,
  `--model-loader-extra-config`.
- Managed tuning and parsers: `--max-model-len`, `--max-num-seqs`,
  `--gpu-memory-utilization`, `--quantization`, `--kv-offloading-size`,
  `--kv-offloading-backend`, `--cpu-offload-gb`, `--enable-auto-tool-choice`,
  `--tool-call-parser`, `--reasoning-parser`.
- LoRA and server binding: `--enable-lora`, `--max-loras`, `--max-lora-rank`,
  `--lora-modules`, `--host`, `--port`, `--api-key`.

### `spec.gpu`

| Field | Type | Default / Bounds | Description |
|---|---|---|---|
| `count` | integer | `1`, range `1–8` | Number of GPUs requested per pod |

### `spec.scaling`

| Field | Type | Default / Bounds | Description |
|---|---|---|---|
| `minReplicas` | integer | `0`, min `0` | `0` stops the model when idle; requests return `503` and wake it |
| `maxReplicas` | integer | `1`, min `1` | Maximum replicas KEDA may scale to |
| `idleSeconds` | integer | `1800`, min `300` | Seconds without traffic before scaling to zero (`cooldownPeriod`) |

To pin a model on or off without editing the claim, annotate its
`ScaledObject`:

```bash
kubectl -n llm annotate scaledobject/<claim> autoscaling.keda.sh/paused-replicas=1               # keep on
kubectl -n llm annotate --overwrite scaledobject/<claim> autoscaling.keda.sh/paused-replicas=0   # keep off
kubectl -n llm annotate scaledobject/<claim> autoscaling.keda.sh/paused-replicas-                # automatic
```

### `spec.cache`

| Field | Type | Default / Bounds | Description |
|---|---|---|---|
| `kvOffload.enabled` | boolean | `false` | Keeps evicted KV cache in host memory |
| `kvOffload.sizeGB` | integer | `16`, min `1` | Host-memory offload size in GiB (`--kv-offloading-size`) |

### `spec.loraAdapters[]`

Array of LoRA adapters (max `8` items). Both `name` and `image` are required.

| Field | Type | Constraints | Description |
|---|---|---|---|
| `name` | string | max 63, `^xplane-[a-z0-9]([a-z0-9-]*[a-z0-9])?$` | Model name clients send and `AgentgatewayModel` name |
| `image` | string | max 512, digest only | Image holding adapter files at its root, mounted at `/models/loras/<name>` |

### `spec.gateway`

| Field | Type | Default / Bounds | Description |
|---|---|---|---|
| `enabled` | boolean | `false` | Publish the model on `ai-gateway` |
| `completions` | boolean | `false` | Route `/v1/completions` to this model; one claim per gateway |
| `canaries[].adapter` | string | required, max 63 chars | Name of an entry in `spec.loraAdapters[]` |
| `canaries[].weightPercent` | integer | required, range `1–99` | Share of base-model traffic sent to that adapter |

`canaries` accepts at most `4` items.

### `spec.resources`

| Field | Type | Description |
|---|---|---|
| `requests` | object | CPU and memory requests for the vLLM container; GPU is added |
| `limits` | object | CPU and memory limits for the vLLM container; GPU is added |

### `spec.healthProbes`

| Field | Type | Bounds | Description |
|---|---|---|---|
| `liveness` / `readiness` | object | — | Override probe timing on the vLLM container |
| `initialDelaySeconds` | integer | min `0` | Delay before the first probe runs |
| `periodSeconds` | integer | min `1` | Seconds between probes |
| `timeoutSeconds` | integer | min `1` | Seconds before a probe times out |
| `failureThreshold` | integer | min `1` | Consecutive failures before acting |

### `spec.networkPolicies`

| Field | Type | Description |
|---|---|---|
| `ingress` | array | Additional `CiliumNetworkPolicy` ingress rules; cannot remove defaults |
| `egress` | array | Additional `CiliumNetworkPolicy` egress rules; cannot remove defaults |

### `spec.observability`

| Field | Type | Default | Description |
|---|---|---|---|
| `metrics.interval` | string | `30s` | Scrape interval for the rendered `VMServiceScrape` |
| `alertingRules.groups` | array | default alerts | Replaces the default alerting rule groups when set |

## Validation rules

The XRD enforces seven CEL rules on `spec`:

1. `scaling.minReplicas <= scaling.maxReplicas`.
2. `gateway.canaries` and `gateway.completions: true` require
   `gateway.enabled: true`.
3. Every `gateway.canaries[].adapter` must match an entry in
   `spec.loraAdapters[].name`.
4. `gateway.canaries[].adapter` names must be distinct.
5. `gateway.canaries[].weightPercent` must sum to at most `99`, leaving traffic
   for the base model.
6. Every `engineArgs` item must be one token matching
   `^--[a-z0-9.-]+(=.*)?$`.
7. No `engineArgs` item may use a managed or forbidden flag listed under
   [`spec.engineArgs`](#specengineargs).

## Status and conditions

The `SERVED MODELS` printer column displays `status.servedModelsSummary`.

| Field | Type | Description |
|---|---|---|
| `status.modelEndpoint` | string | OpenAI-compatible URL of `ai-gateway`, set when `gateway.enabled` is `true` |
| `status.servedModels[].name` | string | Base claim name or `loraAdapters[].name` |
| `status.servedModels[].kind` | enum | `base` or `adapter` |
| `status.servedModels[].canaryWeightPercent` | integer | Canary traffic share (`1–99`), omitted outside a canary split |
| `status.servedModelsSummary` | string | Comma-joined list of `servedModels[].name` |

`status.servedModels` is a routing topology view, not a health signal. Check
the claim conditions instead:

- `Ready` reports whether Crossplane accepted the rendered objects. A stopped
  model stays `Ready`.
- `Serving` reports whether the model runs, with reason `Stopped`, `Starting`,
  or `Available`.

## Adding a model

Add a digest-pinned claim manifest under `apps/base/ai/llm/`, set `model.image`
and parser options as needed, enable `gateway.enabled: true`, and open a pull
request. Reviews and checks follow the host's
[Validation](https://cnref.ogenki.io/docs/platform/gitops/validation/) rules.

Confirm that `spec.gpu.count` fits your GPU node pool limit and that at most
one claim attached to `ai-gateway` sets `gateway.completions: true`.
