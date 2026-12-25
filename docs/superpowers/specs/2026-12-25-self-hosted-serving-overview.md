# Self-hosted LLM serving: review and redesign overview

**Date:** 2026-12-25 · **Status:** design approved by the owner in session; specs and plans for review, nothing implemented · **Scope:** `Smana/crossplane-configuration`, `Smana/ai-native-ref`, `Smana/cloud-native-ref`

## Conclusion

Self-hosted serving stays, as a standalone reference feature that no agent platform depends on. It becomes much smaller: one model on one spot L4 that starts on the first request, weights delivered as a signed image, and one gateway technology shared with Maku. Four specs carry the work, each with its own plan.

```mermaid
flowchart LR
  HF["Hugging Face<br/>fixed revision"] --> CI["CI: build and sign"]
  CI --> REG["ECR / Artifact Registry"]
  C["OpenCode, OpenWebUI, promptfoo<br/>one key each"] --> GW["ai-gateway<br/>agentgateway"]
  GW --> V["vLLM on one spot L4<br/>0 or 1 pod"]
  REG -- "read-only image volume,<br/>signature checked" --> V
  GW -- "request metric" --> K["KEDA"]
  K -- "start; stop after 30 min idle" --> V
```

## Specs and plans

| # | Spec | Plan | Main repository |
|---|---|---|---|
| 1 | [InferenceService](2026-12-25-inferenceservice-slim-design.md) | [plan](../plans/2026-12-25-inferenceservice-slim-plan.md) | crossplane-configuration |
| 2 | [Model weights](2026-12-25-model-weights-images-design.md) | [plan](../plans/2026-12-25-model-weights-images-plan.md) | ai-native-ref, cloud-native-ref |
| 3 | [ai-gateway on agentgateway](2026-12-25-ai-gateway-agentgateway-design.md) | [plan](../plans/2026-12-25-ai-gateway-agentgateway-plan.md) | ai-native-ref |
| 4 | [Platform, clients and demo](2026-12-25-serving-platform-demo-design.md) | [plan](../plans/2026-12-25-serving-platform-demo-plan.md) | ai-native-ref, cloud-native-ref |

```mermaid
flowchart LR
  A["1a: bug-fix release"] --> B["1b: slim API release"]
  W["2: weights image"] --> B
  G["3: ai-gateway"] --> B
  B --> P["4: platform, clients, docs"]
  P --> D1["Demo on aws-0"] --> D2["Demo on gcp-0"]
```

Specs 2 and 3 can run in parallel with 1a. The breaking release (1b) needs the image layout from 2 and the gateway names from 3.

## Owner decisions (2026-12-25)

| # | Decision |
|---|---|
| S1 | Self-hosting is a standalone feature. Maku is an optional client, like any other. |
| S2 | The demo: apply one claim, watch the node, weights, endpoint and metrics appear, then use the model from OpenCode on a small task. |
| S3 | One model on one spot L4 by default. No other model is deployed. |
| S4 | The first request wakes the model; it stops after 30 minutes without traffic. An operator can force it on or off. |
| S5 | No hosted fallback. While the model is off the endpoint returns an error; retrying elsewhere is the client's choice. |
| S6 | Keep `InferenceService` and slim it. No KServe, llm-d or other serving operator. |
| S7 | `ai-gateway` moves to agentgateway, the same tooling as Maku, with its own gateway, keys and policies. |
| S8 | Remove the vLLM Semantic Router. |
| S9 | Weights ship as a signed container image, mounted read-only. |
| S10 | One API key per person or tool, generated in the cluster. A separate OpenBao role may write under `platform/ai-gateway/clients/` only, and only from the `ai-gateway` namespace. |
| S11 | OpenWebUI and promptfoo stay. |
| S12 | Both clouds are supported; AWS is proven first, then GCP. |
| S13 | Approved with the overall design: the agentgateway controller moves out of Maku's layer; hourly token limits live in the gateway, without Valkey; the `v1alpha1` API breaks in place; Llama Guard goes; the owner deletes the old weight storage. |
| S14 | Default model: Gemma 4 26B on the L4, then a bake-off against Muse Glimmer 1.5 and Devstral Small 2. Mistral 5 Nano is an optional last session on one H100, started by the owner. |

## What the review found

Read in code, or reproduced where stated. No live cluster was available.

| # | Finding | Evidence | Fixed by |
|---|---|---|---|
| F1 | **Model download is broken.** `function-kcl` v0.13.3 drops the space before `--revision`; the host moved to it on 2026-12-01, against its own Renovate hold. | Rendered with v0.12.2 and v0.13.3 | 1 |
| F2 | `scaling.minReplicas: 0` becomes 1, because KCL evaluates `0 or 1` to 1. | Reproduced with kcl 0.11.3 | 1 |
| F3 | `cache.kvOffload` offloads model weights, not the KV cache (`--cpu-offload-gb`). | vLLM source, v0.25.0 | 1 |
| F4 | Two of the three autoscaling triggers can never ask for more than 2 replicas: a ratio of at most 1 is read as an average value. | KEDA docs, Kubernetes 1.37 source | 1 |
| F5 | vLLM 0.25.0 matches 73 published advisories, 0.35.0 matches 4. Many only affect image, audio or video models. | GitHub advisories, version ranges compared | 1 |
| F6 | Serving pods receive the Hugging Face token and a Kubernetes API token, and mount weights writable. | Rendered output | 1, 2 |
| F7 | The preload Job installs an unpinned package at run time with internet egress. Nothing verifies the weights. | `main.k` | 2 |
| F8 | Every `ai-gateway` request, hosted models included, crosses one Semantic Router pod with no failure bypass. | `EnvoyPatchPolicy`, Envoy API | 3 |
| F9 | That filter runs before the API-key check, so unauthenticated prompts reach it. The docs say the opposite. | Filter index 0 against Envoy Gateway's order | 3 |
| F10 | Envoy Gateway 1.9.2 matches 10 advisories and Agent Router 1.2.0 matches 6 by version range. Network policy mitigates at least one. | GitHub advisories | 3 |
| F11 | Developers are told to share OpenWebUI's API key. | `coding-clients.md` | 3 |
| F12 | OpenWebUI has open sign-up and makes every new user an admin. | `apps/base/openwebui/app.yaml` | 4 |
| F13 | The GPU node image is pinned to Kubernetes 1.35; the clusters run 1.37. | `gpu-l4-ec2nc.yaml` | 4 |
| F14 | The docs promise per-model read-only cloud identities on AWS and a 30 to 90 second cold start. Neither is supported by the code or a measurement. | Serving pages | 4 |
| F15 | ADR-0003's revisit trigger has fired: KServe's LLM path no longer needs Knative. | KServe v0.21.0 install definitions | 4 |
| F16 | The endpoint picker chart is no longer maintained upstream (it moved to llm-d), and no claim uses it. | GAIE v1.6.0 release notes | 1 |

## Alternatives assessed

| Option | Verdict | Why | Revisit when |
|---|---|---|---|
| KServe 0.21 `LLMInferenceService` | No | `v1alpha2`, cluster-wide Secret write, and [#6816](https://github.com/kserve/kserve/issues/6816) can report Ready with no ready pod | `v1beta1` ships and #6816 is fixed, or we serve multi-GPU models |
| llm-d 1.1 | Later | Its router helps from several replicas; its single-host guides use the same Deployment and KEDA pattern as ours | A model steadily needs more than 2 replicas |
| AIBrix, Dynamo, KAITO, Kthena, OME, KubeRay, production-stack | No | More components, built for multi-node or another cloud, or no gain with one GPU per model | Multi-node serving |
| SGLang | No | No evidence of a gain on an L4; metric names differ | An L4 benchmark shows one |
| **Modelplane 0.8** | Borrow ideas only | It installs its own gateways, cert-manager and vLLM Deployments and assumes it owns the cluster, so it would replace `InferenceService`. DRA is mandatory and nothing shipped scales on load. | A second GPU cluster must run beside the first, and [PR #488](https://github.com/modelplaneai/modelplane/pull/488) ships |
| DRA for GPUs | Not yet | Karpenter's gate is alpha and NVIDIA's GPU plugin is not officially supported | Both graduate |
| Weights streamed from a bucket | Fallback | Probably faster cold, but no built-in signature check was found | The image pull is over a minute slower (spec 2) |

## Proof before commitment

Each plan starts with the check that could change its design.

| Spec | Check | If it fails |
|---|---|---|
| 1 | The first request to a stopped model starts it, on a local cluster | Manual start, automatic stop |
| 2 | A cold pull of the weights image on a real L4 node | Stream from a versioned, read-only bucket |
| 3 | OpenCode, autocomplete and Claude Code requests through the real controller | Return to the owner before deleting Envoy |
| 4 | The complete demo on aws-0 | GCP waits |

Already measured on 2026-12-25 with the pinned agentgateway 1.8.1 proxy, standalone: a request to a dead model returns 503 at once and increments `agentgateway_requests_total` with that model's `backend` label. `agentgateway_gen_ai_server_request_duration` reports the model as `_OTHER` on failure, so it cannot be the wake-up signal.

## Out of scope

- Maku's own model routing. An operator can add this endpoint as a `custom` provider later.
- Enforced daily budgets on the hosted `tier-frontier` model.
- Multi-GPU, multi-node and disaggregated serving. The optional Mistral 5 Nano session is a throwaway Job, not a platform feature.
