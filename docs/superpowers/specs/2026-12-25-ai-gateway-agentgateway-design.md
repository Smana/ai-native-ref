# ai-gateway on agentgateway: design

**Date:** 2026-12-25 · **Status:** design approved in session, spec for review · **Overview:** [self-hosted serving](2026-12-25-self-hosted-serving-overview.md) · **Plan:** [plan](../plans/2026-12-25-ai-gateway-agentgateway-plan.md) · **Scope:** `Smana/ai-native-ref`: `infrastructure/base/`, `clusters/*-ai-gateway/`, `clusters/*-agent-platform/`, `scripts/ci/`

## Conclusion

People and coding clients keep the same URL, behind the gateway technology Maku already uses. Envoy Gateway, Agent Router, the Semantic Router, a rate-limit server and a Valkey are removed: 34 files and about 2,360 lines today. The two gateways share a controller and nothing else.

This reverses the owner's decision of 2026-10-01 to keep `ai-gateway` on Envoy. That decision rested on one unverified point, whether a prompt router could run before model selection. agentgateway 1.8.1 can do it, and the router is going away in any case.

```mermaid
flowchart TB
  subgraph shared["agentgateway-system (shared layer)"]
    CT["controller and CRDs 1.8.1"]
  end
  subgraph people["ai-gateway (serving)"]
    G1["Gateway ai-gateway<br/>API keys, hourly token limits"]
  end
  subgraph runs["agent-gateway (Maku)"]
    G2["agent-router, model-gateway<br/>run tokens"]
  end
  CT --> G1
  CT --> G2
  T["platform-tailscale-general<br/>llm.private-domain"] --> G1
  G1 --> L["vLLM models in llm"]
  G1 --> Z["tier-frontier (Z.ai)"]
```

## Independence from Maku

- The `agentgateway` Flux Kustomization moves from `clusters/*-agent-platform/` to its own shared umbrella entry. Both `ai-gateway` and the agent platform depend on it, and either can be suspended alone.
- The AI Flux sources move with it: the agent platform reads five of them from `ai-gateway`'s umbrella today. It also stops depending on `ai-gateway`.
- The move must not prune the controller or its CRDs: deleting a CRD deletes every gateway object. The plan hands the objects over with pruning disabled first.
- The controller may write proxies only in listed namespaces. `ai-gateway` is added to that list.
- No Secret, policy, rate limit or network path is shared between the two gateways.

## The gateway

| Object | Content |
|---|---|
| `Namespace/ai-gateway` | Restricted Pod Security, default-deny policy |
| `Gateway/ai-gateway` | Class `agentgateway`, listener on 8080; `AgentgatewayModel` and `HTTPRoute` from `llm` and `ai-gateway` may attach |
| `AgentgatewayParameters` | Pinned proxy image, 2 replicas, disruption budget, resources, restricted security context |
| `HTTPRoute/ai-gateway` | Same hostname as today, `llm.${private_domain_name}` |
| `AgentgatewayPolicy` | API keys (strict), hourly token limits, body size limit. Timeouts sit on the tailnet `HTTPRoute`, because policy timeouts do not apply to models attached to a Gateway |
| `AgentgatewayModel/tier-frontier` | The Z.ai model, with the existing key |

Two replicas remove today's single point of failure for the hosted model.

### What clients can call

| Path | Behaviour |
|---|---|
| `/v1/chat/completions`, `/v1/models` | As today |
| `/v1/messages` | New URL for Anthropic clients. Translated for vLLM |
| `/v1/responses` | Translated for models without native support |
| `/v1/completions` | Autocomplete; needs its own route, rendered by the one claim that sets `completions: true` |

A model that is off answers 503 immediately. The model list still shows it, because it can be woken.

## Keys

- One Secret per person or tool in namespace `ai-gateway`, labelled `ai-gateway.ogenki.io/api-key: "true"`. Its value is JSON holding the key and `metadata.client`.
- An External Secrets `Password` generator creates each key on both clouds, so there is one mechanism. The generated value is copied to OpenBao, where its owner reads it. The host's External Secrets identity is read-only by design, so this needs a **new, separate role** that can write under `platform/ai-gateway/clients/` only. The owner approved it on 2026-12-25.
- The gateway removes the key before calling a model and logs the client name, never the prompt or the key.
- Adding a person is one small file. Revoking is deleting it.
- Existing keys are not migrated: `openwebui` and `promptfoo` get new ones, and developers stop using OpenWebUI's.

## Token limits

One local limit in the proxy, keyed on the client name, replaces the shadow budgets:

| Scope | Starting value |
|---|---|
| Self-hosted models | 3,000,000 tokens an hour per client |
| `tier-frontier` | 1,000,000 tokens an hour per client |

- It is enforced. Today's budgets only log.
- Limits are per proxy replica, so two replicas allow up to twice the value, and a restart resets the count. That is acceptable for abuse protection and **is not a spending cap**.
- What we lose: the daily, durable count on the paid `tier-frontier`. A spending alert on the gateway's cost metric replaces it. If a hard cap is needed, Maku's rate-limit server already does that, at the price of coupling the two.
- ADR-0050 is superseded for `ai-gateway`.

## What is removed

`infrastructure/base/envoy-gateway/`, `envoy-gateway-ratelimit/`, `envoy-ai-gateway/`, `llm-gateway/`, `vllm-semantic-router/`, their cloud overlays, their sources, the `MoM` model, the hand-written `ai-gateway-routes/`, and the aws-0 agentgateway proof of concept. The plan first confirms that nothing else uses Envoy Gateway. The leftover model files on Maku's `agent-router` are Maku's concern and stay.

Alerts, dashboards and price rules move to the `agentgateway_*` metrics. `scripts/ci/flux-schema/assert-ai-gateway.py` is rewritten for the new objects.

## Proof before the cut-over

A local k3d cluster runs the real controller, a fake OpenAI backend and the rendered manifests:

1. An OpenCode-shaped streamed chat with tool calls, and `GET /v1/models` (public and stopped models listed, `Internal` backends hidden).
2. A `/v1/completions` call.
3. A streamed `/v1/messages` session with a tool call, as Claude Code sends it.
4. A 90/10 split between a base model and an adapter.
5. A missing key and a wrong key are refused before any backend call (leaving a stopped model's backend counter at zero); the backend never sees a key.
6. A client over its limit gets 429, and another client does not (also checking whether local 429s increment `agentgateway_requests_total`).
7. A stopped model returns 503 and increments the wake-up counter with a stable `backend` label.

If 1, 5 or 7 fails with no fix in our manifests, work stops and the owner decides before anything is deleted.

## Migration

No cluster was running at the time of writing, so there is no traffic to move. The host pull request (namespace, role, rights) merges before anything here. New objects land first, clients switch, and the Envoy stack is deleted in a separate pull request, so the change can be reverted.

If the Envoy stack must run on a cluster before that, bump Agent Router to 1.2.1 and Envoy Gateway to 1.9.5 first.

## Success criteria

| # | Criterion |
|---|---|
| SC1 | The seven proofs pass in CI or a documented local run |
| SC2 | With the agent platform suspended, `ai-gateway` still renders and reconciles, and the reverse |
| SC3 | No `envoyproxy.io` object remains in the rendered bundle |
| SC4 | Each client is distinguishable in metrics or logs, and revocable alone |
| SC5 | No prompt text appears in gateway logs |

## Risks

| Risk | Handling |
|---|---|
| agentgateway's CRDs are `v1alpha1` | Already accepted for Maku; one version for both |
| Adding a model may rename the `backend` label that wakes the others | Proof 7 checks it, and the wake query matches the model name, not its position |
| One controller for both gateways | A controller outage stops configuration changes, not traffic. Verified in the local proof by scaling it to zero |
| Maku upgrades the controller for its own needs | Both gates run in the same `task check` |
