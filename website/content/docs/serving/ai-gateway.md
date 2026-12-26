---
title: AI Gateway
linkTitle: AI Gateway
aliases:
  - /docs/how-it-works/gateways/
  - /docs/platform/ai-platform/gateways/
weight: 20
diataxis: explanation
description: "AI Gateway on agentgateway for humans and coding clients: OpenAI-compatible API, per-client API keys, local token limits, and hosted frontier fallback."
lastVerified: 2026-12-26
---

Humans and coding clients reach self-hosted and frontier models through **`ai-gateway`** (on `agentgateway`, [ADR-0066]({{< relref "/docs/decisions/0066-one-gateway-technology-for-serving-and-agents.md" >}})). It speaks the OpenAI API: a client points at one endpoint, names a model, and never learns which pod answered.

Agent runs never use `ai-gateway`. They call Maku's model gateway and a tool gateway, also on `agentgateway`, with a token of their own: see [Model and tool gateways]({{< relref "/docs/maku-deployment/gateways.md" >}}). The two gateways share only the controller.

![Three gateways side by side: coding clients reach ai-gateway over the tailnet with an API key, while agent runs call the model gateway and the tool gateway with their own token. All of them report to the Victoria stack](/images/diagrams/ai-platform-2.svg)

*Source: [`docs/architecture/ai-platform.drawio`](https://github.com/Smana/ai-native-ref/blob/main/docs/architecture/ai-platform.drawio), page 2.*

## Sending a request {#sending-a-request}

Example (the reference host):

```bash
# What's available
curl -sS https://llm.priv.aws.ogenki.io/v1/models \
  -H "Authorization: Bearer $LLM_API_KEY" | jq '.data[].id'

# Name a model explicitly
curl -sS https://llm.priv.aws.ogenki.io/v1/chat/completions \
  -H "Authorization: Bearer $LLM_API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{
        "model": "xplane-gemma-4-26b",
        "messages": [{"role": "user", "content": "Write a Go worker pool."}]
      }'
```

See [Coding Clients]({{< relref "/docs/serving/coding-clients.md" >}}) for client configuration.

## The request path {#the-request-path}

Each request passes the same three stages, in this order:

![The request path: a laptop over the tailnet, or OpenWebUI and Promptfoo inside the cluster, reach the ai-gateway Service before forwarding to the model's vLLM pod or hosted provider](/images/diagrams/llm-platform-1.svg)

*Source: [`docs/architecture/llm-platform.drawio`](https://github.com/Smana/ai-native-ref/blob/main/docs/architecture/llm-platform.drawio), page 1.*

**Ingress.** External clients arrive over Tailscale at the Cilium Gateway `platform-tailscale-general` and are forwarded by `infrastructure/base/ai-gateway/httproute.yaml` to the `ai-gateway` Service on port 8080. In-cluster clients — OpenWebUI and Promptfoo — address that Service directly. Nothing is reachable from the public internet; see [Private access](https://cnref.ogenki.io/docs/platform/networking/private-access/).

**Authentication and rate limits.** A Gateway-scoped `AgentgatewayPolicy` (`infrastructure/base/ai-gateway/policy.yaml`) enforces strict API-key authentication and local hourly per-client token limits. Each client owns one file in `infrastructure/base/ai-gateway/clients/` that generates a key once and pushes it to OpenBao under `platform/ai-gateway/clients/<client>`. Deleting that file revokes the key without affecting other clients.

| Client id | Who holds it | What it names |
|---|---|---|
| `openwebui` | OpenWebUI, in cluster | Whatever model its user picks |
| `promptfoo` | The evaluation job, in cluster | The models its suites name |

**Routing.** Each `InferenceService` claim publishes an `AgentgatewayModel` and `AgentgatewayBackend` targeting the `ai-gateway` Gateway; hosted models live in `infrastructure/base/ai-gateway/`.

## Frontier models and budgets {#frontier-models}

`tier-frontier` is served by GLM through Z.ai with the platform key, which only the gateway holds. It needs no GPU, so it answers with `llm-platform` suspended. `infrastructure/base/ai-gateway/policy.yaml` sets a separate hourly token limit for `tier-frontier` per client, and `infrastructure/base/ai-gateway/vmrule.yaml` alerts if daily hosted spend crosses its threshold.

## Maku's model gateway {#the-agent-gateway-agent-runs}

Agent runs and the room broker's planner do not call `ai-gateway`. They call Maku's model gateway (`infrastructure/base/agent-gateway/model-gateway/`), which knows each run by its own token, keeps public and internal data on separate listeners, and charges every call to a budget. [Model and tool gateways]({{< relref "/docs/maku-deployment/gateways.md" >}}) covers it on this host; Maku's [Model gateway]({{< maku "install/gateway/" >}}) guide and [ADR-0053]({{< maku "decisions/0053-agent-router-on-agentgateway/" >}}) cover the design.
