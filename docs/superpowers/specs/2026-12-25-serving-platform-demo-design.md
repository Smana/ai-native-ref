# Serving platform, clients and demo: design

**Date:** 2026-12-25 · **Status:** design approved in session, spec for review · **Overview:** [self-hosted serving](2026-12-25-self-hosted-serving-overview.md) · **Plan:** [plan](../plans/2026-12-25-serving-platform-demo-plan.md) · **Scope:** `Smana/ai-native-ref`: `apps/`, `clusters/*-llm-platform/`, GPU node pools, OpenWebUI, promptfoo, docs; `Smana/cloud-native-ref`: GCP ComputeClass, version pins

## Conclusion

One claim, one GPU node, one model, on each cloud. The platform layer becomes the wiring around specs 1 to 3, and it is finished when a person can follow one page from an empty cluster to a useful answer in OpenCode, first on aws-0, then on gcp-0.

## The model

**Default: Gemma 4 26B-A4B**, `RedHatAI/gemma-4-26B-A4B-it-NVFP4` (Apache-2.0, 16.4 GB). It runs on a released vLLM, leaves room for a 64k context, and should be the fastest of the candidates.

| Candidate | Licence | Weights | Independent score | L4 speed, estimated | Catch |
|---|---|---|---|---|---|
| **Gemma 4 26B-A4B** | Apache-2.0 | 16.4 GB | 243 | 50 to 60 tokens/s | Weak on long agentic work |
| Muse Glimmer 1.5 30B | Apache-2.0 | 17.4 GB | 323 | 15, or 30 to 36 with a drafter | Needs a pre-release vLLM image; open bugs in streamed tool calls |
| Devstral Small 2 24B (Mistral) | Apache-2.0 | 16.1 GB | 187 | 16 | 24k to 48k context for one user; community quantization |
| Mistral 5 Nano preview 95B | Modified MIT | 63.3 GB | 33.5 on another scale, against 31.0 for Muse | Does not fit | Needs an H100 and a vLLM nightly |

Scores are Artificial Analysis figures read on 2026-12-25. Nobody has published an L4 measurement for any of them.

- **A bake-off decides**, in under two hours on one L4: Gemma, Muse and Devstral do four small repository tasks in OpenCode, three times each. Another model replaces Gemma only if it passes at least 2 more of the 12 runs and runs on a released vLLM.
- **Mistral 5 Nano is an optional last session**, started by the owner after the main demo works: about $18 for two hours on one H100 in eu-west-3. It stops by itself.
- Both run in a **model lab**: a Job with a deadline, in its own namespace, that downloads weights from Hugging Face. It is not part of the platform. A claim cannot run these candidates, because the composition fixes the vLLM image.
- No autocomplete model and no guardrail model by default. OpenCode uses neither, and each would need a GPU of its own.

## GPU nodes

| Item | AWS | GCP |
|---|---|---|
| Node image | Bottlerocket for Kubernetes 1.37 (F13), following the cluster version | Container-Optimized OS, as today |
| Size | `g6.xlarge` first; the plan checks that 16 GiB of host memory is enough to load the model, and widens to `g6.2xlarge` if not | `g2-standard-4` |
| Faster pulls | Parallel pull and unpack, if spec 2's measurement shows a gain | None: image streaming with image volumes is not documented |
| Limit | `nvidia.com/gpu: "1"`, down from 4 | One node |
| Buying | Spot first, on-demand if none | Spot only, as today |
| Release | Node removed 30 s after the pod stops | Autoscaler default |

- GPUs stay on `nvidia.com/gpu`. DRA waits (overview).
- The composition tolerates `node.cilium.io/agent-not-ready` on GCP, where Cilium uses another taint name, so the toleration does nothing. Plan 1 removes it.
- On-demand fallback on AWS costs about nine times today's spot price ($1.02 against $0.11 to $0.12 an hour on 2026-12-25). An alert fires when the GPU node is on-demand for over an hour.

## Claims and layers

- `apps/base/ai/llm/` holds the one default claim. The current four claims go: What they showed (adapters, canaries, autocomplete) lives on in the examples of `crossplane-configuration`, which its CI renders.
- Both clouds use the same claim. Only `${model_registry}` differs, so the delete patches in `apps/gcp-0/llm/` disappear.
- `llm-platform` stays `suspend: true` in the host by default. Once resumed it costs nothing until the first request, because the model starts at zero.
- The layers depend on: shared agentgateway → `ai-gateway` → `llm-platform`. Neither depends on `agent-platform`.

## Clients

| Client | Change |
|---|---|
| **OpenCode** | The reference client. The page gives a working configuration, the personal key, and what to expect while the model starts |
| **OpenWebUI** | Upgrade from v0.11.3 to v0.14.3 by digest, after reading its migration notes. `DEFAULT_USER_ROLE: pending`, passwords off, ZITADEL only. `ENABLE_PERSISTENT_CONFIG: false`, or the values saved in its database would win. Existing users keep their role until the owner changes it. Its own key. Existing chat data stays on its volume |
| **promptfoo** | New suite: a tool call, a two-step tool loop, structured output, a small edit, a long input. It is the acceptance test for a new model or vLLM version |

promptfoo's nightly schedule would start a GPU every night. It becomes a suspended CronJob, started by hand after a model or engine change.

The first request to a stopped model fails. OpenCode v2.6.7 retries a 503 for about 84 seconds, which is shorter than the expected cold start. So `scripts/ops/wake-model.sh` sends one request and waits until the model answers.

## Observability

- Alerts: the model was asked for and did not start within 20 minutes (spec 1); the GPU node has been on-demand for an hour; hosted `tier-frontier` spend passes a daily threshold (spec 3).
- A stopped model raises no alert.
- The serving dashboard (alongside the gateway dashboard from spec 3): replicas wanted and ready, time spent starting, tokens per second, time to first token, GPU hours and an upper bound of their cost.

## Documentation

| Page | Change |
|---|---|
| `serving/_index.md`, `ai-gateway.md`, `autoscaling-and-gpu.md`, `coding-clients.md`, `observability.md` | Rewritten for the new design; F9, F11 and F14 corrected; only measured cold-start figures |
| `reference/inference-service.md` | Regenerated from the new XRD |
| `serving/demo.md` (new) | The demo, start to finish |
| `docs/architecture/llm-platform.drawio` | Replaced by a mermaid diagram in the page |
| `HOST-CONTRACT.md` | `model_registry` added; Envoy namespaces and the EFS CSI driver removed |

Decision records:

| Record | Status |
|---|---|
| 0003, vLLM production-stack over KServe | Superseded: a plain vLLM Deployment under our own API, compared again in December 2026 |
| 0004, S3 Files and 0021, Cloud Storage FUSE | Superseded: signed weights images |
| 0050, token budgets | Superseded for `ai-gateway`: hourly limits in the proxy |
| New | One gateway technology for people and agents |
| New | Scale to zero, woken by a gateway metric, without a hosted fallback |

The new numbers are taken after checking Maku's records, which share the sequence.

## The demo

1. Show the cluster with `llm-platform` resumed: the Flux-reconciled claim is `Ready`, `Serving` is `Stopped`, and no GPU node or model pod exists.
2. Inspect the claim and the resources it created (Deployment at 0 replicas, Service, KEDA `ScaledObject`, gateway route).
3. Send the first request. It fails with 503; show KEDA react, the node arrive, the image mount, the pod become ready.
4. Open OpenCode on a prepared small repository and give it one task with a failing test. It reads, edits, runs the test.
5. Show the dashboard: cold start, tokens per second, cost.
6. Wait for the idle stop, or force it, and show the node leave.

The prepared repository and its tasks live in `examples/serving/demo/`, with a script that makes a fresh copy and checks the result. The model must pass that task 4 times out of 5 before it is shown to anyone.

## Live proof

- **aws-0 first**, in one session with a written checklist: spec 2's pull measurement, the driver check, the wake-up, the demo five times, the idle stop, a spot interruption, then results in `docs/runbooks/serving/results-aws-0-<date>.md`.
- **gcp-0 second**, the same checklist. GCP is documented as supported only after that.
- Both sessions are started and paid for by the owner. No agent creates or destroys a cluster.

## Success criteria

| # | Criterion |
|---|---|
| SC1 | From a resumed platform to a first answer, with only the demo page, on both clouds |
| SC2 | Cold start measured at least three times per cloud and published with its date |
| SC3 | The GPU node disappears after the idle period with no manual action |
| SC4 | The default claim is byte-identical on both clouds before substitution |
| SC5 | New OpenWebUI users have no access until approved |
| SC6 | `task check` and `task docs` pass; no page describes a removed component |

## Not in this spec

Serving several models at once, GPU sharing, adding the endpoint to Maku, and a public endpoint.
