---
title: One gateway technology for serving and agents
linkTitle: 0066 · One gateway technology
weight: 660
description: Both ai-gateway (people and coding clients) and Maku's agent-gateway run on agentgateway with separate gateways, keys, policies, and network paths, sharing only the controller.
lastVerified: 2026-12-26
---

**Status**: Accepted
**Date**: 2026-12-26
**Deciders**: Smana (Platform Owner)
**Related Spec**: [`ai-gateway` on `agentgateway` design](https://github.com/Smana/ai-native-ref/blob/main/docs/superpowers/specs/2026-12-25-ai-gateway-agentgateway-design.md)
**Supersedes (in part)**: [ADR-0050]({{< relref "/docs/decisions/0050-token-budgets-envoy-gateway-rate-limit.md" >}}) for `ai-gateway` only

---

## Context

The platform ran two separate gateway stacks: `agentgateway` for Maku's `agent-gateway`
([ADR-0053](https://maku.build/docs/decisions/0053-agent-router-on-agentgateway/)), and Envoy
Gateway with Agent Router, the vLLM Semantic Router, a global rate-limit server, and Valkey for
`ai-gateway`.

Keeping `ai-gateway` on Envoy rested on one point: whether a prompt router could run before model
selection. `agentgateway` supports that path, and the Semantic Router is being removed anyway so
that one self-hosted model and one hosted model need no classifier proxy in front of them.

Operating Envoy Gateway beside `agentgateway` also created concrete risks:

- Two gateway stacks to patch and upgrade, matching 16 published advisories by version range
  across Envoy Gateway 1.9.2 (10) and Agent Router 1.2.0 (6).
- One unprotected Semantic Router pod sitting in front of every `ai-gateway` request — hosted
  models included — with no failure bypass.
- Because that filter ran before API-key authentication, unauthenticated prompts could reach it.

---

## Decision Drivers

- **One gateway stack to operate**: share controller upgrades, CRDs, and metrics across serving and
  agents.
- **Fault and policy isolation**: `ai-gateway` and Maku's `agent-gateway` must suspend and evolve
  independently, with no shared keys, limits, or network paths.
- **Client compatibility**: keep OpenAI Chat Completions, `/v1/completions`, Anthropic
  `/v1/messages`, and `/v1/responses` behind the same hostname.
- **Least exposure**: authenticate strictly before routing, remove client keys before calling
  backends, and never log prompt text.

---

## Considered Options

### Option 1: Keep Envoy Gateway for `ai-gateway`

Upgrade Envoy Gateway and Agent Router in place and leave `ai-gateway` on a separate stack from
Maku.

**Pros**:
- No migration of gateway manifests or metrics.
- Keeps Valkey-backed daily global token budgets on `ai-gateway`.

**Cons**:
- Two gateway stacks, CRDs, and upgrade trains to maintain.
- Carries the Semantic Router, rate-limit server, and Valkey for a small serving footprint.

### Option 2: Share one `Gateway` object between people and agents

Route both human/coding clients and Maku agent runs through Maku's `agent-gateway`.

**Pros**:
- Single proxy deployment and single rate-limit server.

**Cons**:
- Couples serving availability, keys, and lifecycle to Maku. Suspending one affects the other.
- Mixes human API-key traffic with agent run-token traffic under one policy surface.

### Option 3: `agentgateway` for both, separate gateways and policies, shared controller

Move the `agentgateway` controller and CRDs into a shared umbrella layer. Run `ai-gateway` as its
own `Gateway` (`infrastructure/base/ai-gateway/`), with separate API keys, policies, and network
policy. Remove Envoy Gateway, Agent Router, the Semantic Router, `ai-gateway`'s rate-limit server,
and its Valkey.

**Pros**:
- One gateway technology and one controller across both verticals.
- Complete runtime separation: no Secret, policy, rate limit, or network path is shared between
  `ai-gateway` and `agent-gateway`.
- Two proxy replicas remove the single-pod failure point for hosted model traffic.
- Strict API-key validation runs before model selection and strips the key before calling backends.

**Cons**:
- `agentgateway`'s CRDs are still `v1alpha1`.
- Local token limits reset on proxy restart and apply per replica rather than globally.

---

## Decision Outcome

**Chosen option**: **Option 3 — `agentgateway` for both, separate gateways and policies, shared
controller.**

**Rationale**: Sharing only the controller eliminates the second gateway stack and its 16 version-range
advisories without coupling people's serving traffic to Maku's run traffic. `ai-gateway` keeps the
same public hostname and translates `/v1/messages` and `/v1/responses` for vLLM, while Maku keeps
its own `agent-gateway` and global rate-limit server (`infrastructure/base/agent-gateway/ratelimit.yaml`,
`infrastructure/base/agent-gateway/kvstore.yaml`).

---

## Consequences

### Positive

- One controller and one CRD version to operate and upgrade.
- Each vertical can be suspended independently while sharing the controller layer.
- Strict authentication (`infrastructure/base/ai-gateway/policy.yaml`) runs before routing, uses
  one Secret per person or tool labelled `ai-gateway.ogenki.io/api-key: "true"`, and records only
  the client name in access logs.
- Removes the single-pod Semantic Router, Envoy Gateway, Agent Router, and `ai-gateway`'s Valkey.

### Negative

- **Local, per-replica token limits**: `ai-gateway` enforces hourly limits in memory per proxy
  replica (3,000,000 tokens/hour on self-hosted models and 1,000,000 tokens/hour on
  `tier-frontier`). With two replicas, a client can spend up to twice that before hitting `429`,
  and a restart resets the counter. This protects against abuse, not against a monthly budget
  overrun.
- **No durable daily cap on `tier-frontier`**: replaced by the `HostedModelSpendHigh` cost alert
  in `infrastructure/base/ai-gateway/vmrule.yaml`.
- **Alpha CRD API**: `agentgateway.dev/v1alpha1` may change across controller upgrades. Both
  gateway render gates run in the same CI check to catch drift before rollout.

### Neutral

- Maku's `agent-gateway` is unchanged and keeps its Valkey-backed daily rate limits
  ([ADR-0050]({{< relref "/docs/decisions/0050-token-budgets-envoy-gateway-rate-limit.md" >}})).
- A controller outage halts configuration changes only; existing proxy pods continue serving
  traffic.
- **Trigger to revisit this ADR**:
  - `agentgateway`'s API leaves alpha and warrants a manifest migration.
  - Multiple self-hosted models require automatic classifier-driven routing.
  - `tier-frontier` requires a hard, durable daily spend cap enforced in the data path.

---

## Implementation Notes

- Shared controller and CRDs live in the shared `agentgateway-system` layer.
- `ai-gateway` manifests live in `infrastructure/base/ai-gateway/` (`gateway.yaml`,
  `parameters.yaml`, `httproute.yaml`, `policy.yaml`, `tier-frontier.yaml`, `vmrule.yaml`).
- `scripts/ci/flux-schema/assert-ai-gateway.py` validates the `agentgateway` policy invariants,
  including requiring `metadata.client` on every API key so rate-limit buckets cannot collapse.

---

## References

- [ADR-0050]({{< relref "/docs/decisions/0050-token-budgets-envoy-gateway-rate-limit.md" >}}) —
  Token budgets on Envoy Gateway's global rate limit
- [ADR-0053](https://maku.build/docs/decisions/0053-agent-router-on-agentgateway/) —
  Agent router on `agentgateway`
- [`ai-gateway` on `agentgateway` design](https://github.com/Smana/ai-native-ref/blob/main/docs/superpowers/specs/2026-12-25-ai-gateway-agentgateway-design.md)
