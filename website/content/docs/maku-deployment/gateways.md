---
title: Model and tool gateways
linkTitle: Model and tool gateways
weight: 5
diataxis: explanation
description: "How an agent run on this host reaches language models and read-only cluster tools: two agentgateway proxies, one token per run, providers split by data class, guardrails and budgets."
lastVerified: 2027-01-02
---

Every call an agent run makes out of its sandbox goes through one of two
[agentgateway](https://agentgateway.dev/) proxies. The **model gateway** reaches language models; the
**tool gateway** reaches read-only cluster tools. Both know the run by its own short-lived token, and
neither passes that token on to a provider or a tool server.

![Three gateways side by side: people's coding clients reach ai-gateway with an API key; an agent run sends model calls to the model gateway, which routes to Z.ai, Moonshot, Mistral, Gemini or Claude, and cluster-tool calls to the tool gateway, which applies guardrails before Flux, VictoriaMetrics and VictoriaLogs](/images/diagrams/ai-platform-2.svg)

*Source: [`docs/architecture/ai-platform.drawio`](https://github.com/Smana/ai-native-ref/blob/main/docs/architecture/ai-platform.drawio), page 2.*

People's coding clients use a third gateway, `ai-gateway`, described in [AI Gateway]({{< relref "/docs/serving/ai-gateway.md" >}}).

## How a run reaches a model {#models}

A run never holds a provider key. Its token names a data class and a model alias, and the run calls
that alias on its class's listener. A run on public data cannot reach the `internal` listener, so
internal code never leaves for a provider that is not cleared for it
([ADR-0054]({{< relref "/docs/decisions/0054-agent-model-providers-anthropic-direct.md" >}})).

Example (the reference host): the aliases each listener serves.

| Alias | `public` listener | `internal` listener |
|---|---|---|
| `agent-default`, `tier-frontier` | Z.ai GLM-5.4 | Claude Opus 5.5 |
| `tier-standard` | Z.ai GLM-5.3 FlashX | Claude Sonnet 5.5 |
| `tier-light` | Z.ai GLM-5.3 Flash | Claude Haiku 5.5 |
| `kimi-frontier` | Moonshot Kimi K3.1 Pro | — |
| `mistral-standard`, `mistral-light` | Mistral Medium, Mistral Small | — |
| `gemini-standard`, `gemini-light` | Gemini 4 Neon, Gemini 4 Hydrogen on Vertex AI | — |

**Gemini is keyless.** The model gateway's ServiceAccount calls Vertex AI with a prediction-only
role. On GKE it gets that role through Workload Identity; on EKS, Pod Identity gives it an AWS role
that Google Cloud trusts through Workload Identity Federation. The host contract names the variables
both clusters provide.

The broker's planner, which drafts an issue from a Slack thread or a coding-agent hand-off, uses the
same gateway on a third listener, with GLM-5.4.

## Which role runs on which model {#roles}

The factory picks a model per role. Reviewing with a different model family from the one that wrote
the code catches mistakes the author's model shares ([Maku ADR-0058]({{< maku "decisions/0058-reviewer-on-another-model/" >}})).

| Role | Model on public data | Effort |
|---|---|---|
| Implementer, tester and other runs | The workflow's tier, `agent-default` unless a label pins another alias | Default |
| Reviewer, in every workflow | `gemini-standard` | Medium |
| Scoper, in the `careful` workflow | `agent-default` (`frontier` tier) | Low |
| Security reviewer, in the `thorough` workflow | `gemini-standard` | Medium |

On internal data, Gemini is out of reach, so Reviewer and Security reviewer run on their tier's Claude model.

**A Gemini run uses the OpenHands harness.** OpenCode is the default harness—keeping the scoper on
`agent-default` keeps planning on OpenCode—and because OpenCode cannot yet call Vertex AI through the
gateway, the factory moves a run on a Gemini alias to OpenHands and says so in the room. The choice
lives in `tooling/base/agent-factory/resources/factory.yaml`: `workflows` for the models,
`defaults.harness` for the harness.

## Budgets on every model call {#budgets}

The model gateway charges each call, at completion, to three buckets on the shared `agent-ratelimit`
server: the run's, the whole fleet's, and Anthropic's. It costs each call from the same price table the
factory's meter uses (`spec.prices` in the `Factory` object), so a budget and a bill agree. Once a
bucket is spent, the next call gets HTTP 429 with the reason `gateway_budget_exhausted`.

The harness keeps its own running cost from `runController.model.gateway.prices` in
`infrastructure/base/room-broker/helmrelease.yaml`. It nudges the agent to wrap up at 80 % of the
run's cap and checkpoints its work; the meter still settles the real cost. Maku explains the layers
in [Model routing and cost]({{< maku "concepts/routing-and-cost/" >}}).

## Cluster tools for triager runs {#cluster-tools}

A triager run is a read-only run that investigates or plans, such as the scoper. On internal data it
gets a second MCP server named `cluster` beside its room tools. Through the tool gateway it can read cluster state, metrics and
logs: 31 read-only tools from the Flux Operator, VictoriaMetrics and VictoriaLogs MCP servers. No
other role gets the server, and it offers no write tool.

```mermaid
sequenceDiagram
  autonumber
  participant H as Triager run
  participant B as Room bridge
  participant G as Tool gateway
  participant S as MCP server
  H->>B: may I call this tool?
  alt tool on the read-only list
    B-->>H: yes
    H->>G: call, with the run's own token
    G->>G: check the audience and the role's tool list
    G->>S: call, token dropped
    S-->>G: result
    G-->>H: result, secrets masked
  else any other tool
    B-->>H: a write, so a person decides or it is denied
  end
```

Two locks hold every call. The gateway decides which tools a role and data class may use. The room
bridge treats any tool outside `readOnlyTools` as a write: in an attended room a person decides, and
in an unattended one it is denied. The settings are `runController.clusterTools` in
`infrastructure/base/room-broker/helmrelease.yaml`; Maku documents them in
[Cluster tools]({{< maku "install/cluster-tools/" >}}).

## Guardrails on every tool call {#guardrails}

The tool gateway checks each MCP call before and after the server sees it.

| Guardrail | What it does |
|---|---|
| **No Secret reads** | A reviewer, tester or triager on internal data that lists Kubernetes objects of kind `Secret` gets a tool error; the call never reaches the server |
| **Masked output** | Private keys, GitHub tokens, JWTs, AWS access keys, bearer tokens and `password=` or `token=` pairs in a result are replaced |
| **Call rate** | 60 tool calls a minute per run, with a burst of 20, on each gateway replica; a refused call answers a tool error |
| **Per-role servers** | A tool server is contacted only for the roles whose profile names it |
| **No token forwarding** | The gateway verifies the run's token and drops it; no MCP server ever sees it |

For example, a log line a tool returns reaches the agent masked:

```text
before:  connecting with password=s3cr3t-value-123 to db
after:   connecting with password=[MASKED:pair] to db
```

The role profiles live in `infrastructure/base/agent-gateway/profiles/`, one per role and data class.
`scripts/ci/gen-capabilities.py`, run with `--write`, turns them into the gateway's policies, and `task check`
fails on a policy edited by hand.

## What both gateways report {#telemetry}

Both proxies write access logs to VictoriaLogs, `agentgateway_*` metrics to VictoriaMetrics, and a
span per call to the trace collector. The factory's meter reads the model gateway's token series to
price each run. [Observability]({{< relref "/docs/serving/observability.md" >}}) shows the whole
picture.
