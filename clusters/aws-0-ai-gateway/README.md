# AI gateway — Flux umbrella

Aggregated by `../aws-0/ai-gateway.yaml` (and `../gcp-0/ai-gateway.yaml` on gcp-0). CPU only. It
serves self-hosted models from `llm-platform` and hosted frontier models (`tier-frontier`) on
`agentgateway`, sharing only the controller from `agentgateway-system` with `agent-platform`.

| Child Kustomization | Path | Holds |
|---|---|---|
| `serving-gateway` | `infrastructure/aws-0/ai-gateway` | The `ai-gateway` Gateway (`agentgateway`), per-client API keys (`clients/`), local token limits, `tier-frontier` hosted model, model price catalog, tailnet `HTTPRoute`, `VMPodScrape`, and spending alert (`vmrule.yaml`) |

The shared controller and AI Flux sources live in `clusters/aws-0-agentgateway-system/` (umbrella
`agentgateway-system`), which both `ai-gateway` and `agent-platform` depend on.

## Secrets this layer reads and writes

| Secret | Store | Read / written by | Notes |
|---|---|---|---|
| `platform/runlore/credentials`, property `GLM_API_KEY` | OpenBao `platform/` kv-v2 mount, restored on every rebuild | `ai-gateway/zai-api-key` ExternalSecret | Required for `tier-frontier` calls to Z.ai |
| `ai-gateway/clients/<client>` | OpenBao `platform/` kv-v2 mount (written by `PushSecret` via `SecretStore/ai-gateway-keys`) | Generated in-cluster by ESO `Password` generator (`CreatedOnce`) in `infrastructure/base/ai-gateway/clients/`, pushed to OpenBao, and read by `apps` (OpenWebUI), `promptfoo`, and humans | Revoke a client by deleting its file in `infrastructure/base/ai-gateway/clients/` and its entry in `kustomization.yaml` (`deletionPolicy: Delete` removes the key from OpenBao) |

Check the Z.ai key source:

```bash
bao kv metadata get -mount=platform runlore/credentials
```

Read a client key (owner only; never print or commit it):

```bash
bao kv get -mount=platform -field=api_key ai-gateway/clients/smana
```

## Teardown

Tear down `llm-platform` first (`../aws-0-llm-platform/README.md` -> Full teardown) — it depends on
`serving-gateway`, and deleting the Gateway every `InferenceService` route binds to stalls its next
reconcile.

Deleting the umbrella orphans its child (`deletionPolicy: Orphan`). Suspend `ai-gateway` first — it
still reconciles it back otherwise — then delete `serving-gateway`. Never delete `agentgateway`
from `agentgateway-system`: removing its CRDs deletes every gateway on the cluster, including the
agent platform's.

```bash
flux suspend kustomization ai-gateway -n flux-system
flux delete kustomization serving-gateway -n flux-system --silent
```
