# LLM Platform — opt-in Flux umbrella

The 4 child Flux Kustomizations in this directory are aggregated by the
umbrella at `../aws-0/llm-platform.yaml`. This directory is a
**sibling** of `clusters/aws-0/` — not a sub-path — so that
`flux-system` (which recursively syncs `clusters/aws-0/`) does
not auto-discover the children and bypass the umbrella's
`spec.suspend: true` gate. The umbrella defaults to
`spec.suspend: true`, so none of these children — and therefore none of
the LLM-platform resources — are created on a fresh cluster.

| Child Kustomization | Path | Resources |
|---|---|---|
| `runtimeclass-nvidia` | `infrastructure/base/runtimeclass-nvidia` | RuntimeClass `nvidia` (Bottlerocket NVIDIA AMI advertises GPU natively — no DaemonSet) |
| `llm-platform-gpu-nodepools` | `infrastructure/base/karpenter-nodepools-gpu` | Karpenter `gpu-l4` NodePool + EC2NodeClass |
| `llm-platform-apps` | `apps/llm` | Shared dashboards/alerts + OpenWebUI + InferenceService claims |
| `llm-platform-promptfoo` | `tooling/base/promptfoo` | Promptfoo eval CronJob — gated under the LLM umbrella |

The gateway layer these children attach to is the `ai-gateway` umbrella (`serving-gateway`),
suspended by default: resume it first. See [`../aws-0-ai-gateway/README.md`](../aws-0-ai-gateway/README.md).

## Model weights

Weights are delivered as signed OCI image volumes — no cluster-side download job or writable weights
volume is used. See [`models/README.md`](../../models/README.md) for the catalogue and image build
workflow.

## Client tier

| Client | Role | Backing model | Reference |
|---|---|---|---|
| **OpenCode TUI** | Coding-agent client | `xplane-gemma-4-26b` / `tier-frontier` | [Coding clients](https://airef.ogenki.io/docs/use/coding-clients/) |
| **Continue VSCode** | IDE chat + completion | `xplane-gemma-4-26b` | [Coding clients](https://airef.ogenki.io/docs/use/coding-clients/) |
| **OpenWebUI** | Web chat in-cluster | `xplane-gemma-4-26b` / `tier-frontier` | `apps/base/openwebui/app.yaml` |

## Enable

```bash
# llm-platform dependsOn ai-gateway; resume it first or llm-platform stalls
# on "dependency 'flux-system/serving-gateway' is not ready".
flux resume kustomization ai-gateway -n flux-system
flux resume kustomization llm-platform -n flux-system
```

After resume, watch the children come up:

```bash
flux get kustomizations -n flux-system | grep llm-platform
```

Client API keys are generated and published automatically by `serving-gateway`; see
[`../aws-0-ai-gateway/README.md`](../aws-0-ai-gateway/README.md#secrets-this-layer-reads-and-writes).

## Disable (preserve cluster state)

```bash
flux suspend kustomization llm-platform -n flux-system
```

Suspend stops reconciliation but does **not** delete in-cluster
resources — children, vLLM pods, GPU NodePool, etc. all stay until
explicitly removed.

## Full teardown

```bash
flux suspend kustomization llm-platform -n flux-system
flux delete kustomization \
  llm-platform-apps llm-platform-gpu-nodepools llm-platform-promptfoo runtimeclass-nvidia \
  -n flux-system --silent
```

## Whole-cluster destroy (including this LLM stack)

```bash
# 1. Drop LLM workloads in K8s first.
flux suspend kustomization llm-platform -n flux-system
flux delete kustomization \
  llm-platform-apps llm-platform-gpu-nodepools llm-platform-promptfoo runtimeclass-nvidia \
  -n flux-system --silent

# 2. Walk all host stacks in reverse — single y/n prompt at the start.
cd opentofu/
terramate script run --reverse destroy
```

Persistent model registries (`opentofu/aws/model-registry`) outlive clusters and are never destroyed
by the default destroy script.
