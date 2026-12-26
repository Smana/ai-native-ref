# LLM Platform — opt-in Flux umbrella (GCP)

The 2 child Flux Kustomizations in this directory are aggregated by the umbrella at
`../gcp-0/llm-platform.yaml`. This directory is a **sibling** of `clusters/gcp-0/` — not a
sub-path — so that `flux-system` (which recursively syncs `clusters/gcp-0/`) does not
auto-discover the children and bypass the umbrella's `spec.suspend: true` gate. The umbrella
defaults to `spec.suspend: true`, so none of these children — and therefore none of the
LLM-platform resources — are created on a fresh cluster.

GCP analogue of `clusters/aws-0-llm-platform/`. The gateway layer (`serving-gateway`) is the
separate `ai-gateway` umbrella (`../gcp-0/ai-gateway.yaml` -> `../gcp-0-ai-gateway/`), which
`llm-platform` depends on.

| Child Kustomization | Path | Resources |
|---|---|---|
| `llm-platform-apps` | `apps/gcp-0/llm` | Shared dashboards/alerts + InferenceService claims |
| `llm-platform-promptfoo` | `tooling/base/promptfoo` | Promptfoo eval CronJob — gated under the LLM umbrella |

## Model weights

Weights are delivered as signed OCI image volumes from Artifact Registry — no writable weights
bucket or FUSE sidecar is used. See [`models/README.md`](../../models/README.md) for the catalogue
and image build workflow.

## Two absences, not oversights

- **No `gpu-nodepools` child.** `infrastructure/gcp-0/computeclass/gpu-l4.yaml` already
  provisions `g2` + `nvidia-l4` on spot, applied by the always-on `infrastructure`
  Kustomization in `clusters/gcp-0/`. There is nothing GPU-capacity-related left for this umbrella
  to gate — the LLM apps just consume a ComputeClass that exists regardless of whether this
  umbrella is suspended.
- **No `runtimeclass-nvidia` child.** That exists on `aws-0` only because Bottlerocket's NVIDIA AMI
  advertises `nvidia.com/gpu` through kubelet natively and crashloops the upstream device plugin —
  the RuntimeClass is a workaround so the scheduler still has something to map
  `runtimeClassName: nvidia` onto. GKE manages GPU drivers itself and needs no
  `runtimeClassName` at all (see the header comment in `infrastructure/gcp-0/computeclass/gpu-l4.yaml`)
  — there is nothing this child would even be gating.

## Notes

- **KEDA runs on gcp-0.** `infrastructure/gcp-0/kustomization.yaml` pulls the shared `../base/keda`,
  so the composition's per-claim `ScaledObject` has a controller. Unlike `aws-0`, gcp-0's
  `infrastructure` Kustomization health-checks nothing, KEDA included: a check on KEDA alone would
  wedge everything downstream of it.
- **GPU quota.** Resuming provisions spot `g2` + `nvidia-l4` capacity when an `InferenceService`
  schedules a pod, subject to the project's `GPUS_ALL_REGIONS` quota.

## Enable

```bash
flux resume kustomization ai-gateway -n flux-system
flux resume kustomization llm-platform -n flux-system
```

After resume, watch the children come up:

```bash
flux get kustomizations -n flux-system | grep llm-platform
```

Enabling `llm-platform` provisions real GPU spot capacity (`g2` + `nvidia-l4`, see
`infrastructure/gcp-0/computeclass/gpu-l4.yaml`) the moment an `InferenceService` claim schedules a
pod — this is not free.

## Disable (preserve cluster state)

```bash
flux suspend kustomization llm-platform -n flux-system
```

Suspend stops reconciliation but does **not** delete in-cluster resources — children, vLLM pods,
GPU nodes, etc. all stay until explicitly removed.

## Full teardown

```bash
flux suspend kustomization llm-platform -n flux-system
flux delete kustomization \
  llm-platform-apps llm-platform-promptfoo \
  -n flux-system --silent
```

This leaves the gateway layer running: the `ai-gateway` umbrella and its children are separate.
Persistent Artifact Registry model repositories (`opentofu/gcp/model-registry`) outlive clusters.
