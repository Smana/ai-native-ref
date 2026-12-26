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
| `llm-platform-promptfoo` | `tooling/base/promptfoo` | Nightly Promptfoo eval CronJob — gated under the LLM umbrella so it doesn't fire when SR is suspended |

The gateway layer these children attach to is the `ai-gateway` umbrella, suspended by default:
resume it first. See `../aws-0-ai-gateway/README.md`.

## Client tier

Three canonical client surfaces consume the platform. Each has a defined role:

| Client | Role | Backing model | Migration spec |
|---|---|---|---|
| **OpenCode TUI** | Experimental occasional-use coding-agent client (Claude Code stays primary) | `xplane-qwen-coder` (primary); per-subagent dispatch (qwen3-8b for review/plan/Explore) | [`Smana/opencode-config`](https://github.com/Smana/opencode-config) — `docs/2026-05-05-opencode-migration-design.md` |
| **Continue VSCode** | IDE inline FIM tab-completion + chat | `xplane-qwen-coder-fim` (FIM); `xplane-qwen-coder` (chat) | per-laptop config in [Coding clients](https://airef.ogenki.io/docs/use/coding-clients/) |
| **OpenWebUI** | Web chat for non-coding general questions | `MoM` (SR cascade routes by domain) | configured via `apps/base/openwebui/app.yaml` |

Once enabled, see [Coding clients](https://airef.ogenki.io/docs/use/coding-clients/)
for copy-paste configuration and verification with `curl` (covers
common failure modes: 404 model-not-found, missing/invalid API key,
tab-complete falling back to chat).

## Enable

```bash
# llm-platform dependsOn ai-gateway; resume it first or llm-platform stalls
# on "dependency 'flux-system/ai-gateway' is not ready".
flux resume kustomization ai-gateway -n flux-system
flux resume kustomization llm-platform -n flux-system
```

After resume, watch the children come up:

```bash
flux get kustomizations -n flux-system | grep llm-platform
```

The OpenTofu side (`opentofu/aws/llm-platform/`) is gated separately with
`$TM_LLM_PLATFORM_ENABLED=true`. Both gates must be released for an
end-to-end deploy. See `opentofu/aws/llm-platform/README.md`.

### AWS Secrets Manager bootstrap

See [`../aws-0-ai-gateway/README.md`](../aws-0-ai-gateway/README.md#secrets-this-layer-reads):
`platform-llm-api-keys` backs the gateway layer's own auth, not just this umbrella's apps.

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

# Then drop the AWS-side resources:
TM_LLM_PLATFORM_ENABLED=true terramate -C opentofu/aws/llm-platform script run destroy
```

## Whole-cluster destroy (including this LLM stack)

`terramate script run --reverse destroy` from `opentofu/` walks every
stack in reverse dependency order; the LLM platform tofu stack is
opt-in, so the env var must be set:

```bash
# 1. Drop LLM workloads in K8s first (so EFS mount targets and EKS
#    Pod Identity associations have no live consumers when tofu
#    destroy runs).
flux suspend kustomization llm-platform -n flux-system
flux delete kustomization \
  llm-platform-apps llm-platform-gpu-nodepools llm-platform-promptfoo runtimeclass-nvidia \
  -n flux-system --silent

# 2. Walk all stacks in reverse — single y/n prompt at the start.
cd opentofu/
TM_LLM_PLATFORM_ENABLED=true terramate script run --reverse destroy
```

**Data preserved** (orphan policy on the Crossplane Bucket MRs — see
`infrastructure/base/cloudnative-pg/s3-bucket.yaml` and
`security/base/openbao-snapshot/s3-bucket.yaml`; the model weights bucket
manifest was retired in favor of OCI model-weights images, see
`models/README.md`):

- `s3://eu-west-3-ogenki-llm-models/` — the Hugging Face model weights
- `s3://eu-west-3-ogenki-cnpg-backups/` — Zitadel + Harbor + image-gallery Postgres backups
- `s3://eu-west-3-ogenki-openbao-snapshot/` — OpenBao raft DR snapshots

The S3 Files filesystem (`fs-...`) and access points are *not*
preserved — they're recreated on the next deploy, and the underlying
S3 bucket data is what they re-mount.

The retired `v0.9.33` Qwen/LlamaGuard fleet, S3 Files PVC, HuggingFace preload Job/EPI, and hand-written `ai-gateway-routes/` manifests have been removed in preparation for `crossplane-configuration` `v0.10.0`. See `models/README.md` for OCI model-weights images.
