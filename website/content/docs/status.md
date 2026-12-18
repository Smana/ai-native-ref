---
title: Reference deployment status
aliases:
  - /docs/platform/ai-platform/status/
linkTitle: Status
weight: 60
description: "Active reference cluster, pinned Maku release, served repositories, switches in use, self-hosted serving posture, and the latest live validation."
activeCluster: gcp-0
lastVerified: 2026-12-19
---

This page tracks the **reference deployment** on [Cloud Native Reference](https://cnref.ogenki.io/):
which cluster owns intake, which Maku release `main` pins, what is switched on, where self-hosted GPU
serving stands, and what was last checked on a live cluster.

For **Maku product maturity and its roadmap**, see [Maku › Status and roadmap]({{< maku "status/" >}}).

<span id="clusters"></span><span id="rebuild"></span><span id="roadmap"></span><span id="v2-roadmap"></span><span id="experimental"></span>

## Current deployment {#deployment}

| Item | State |
|---|---|
| **Active cluster** | `gcp-0`, pinned in `.github/agent-factory.yaml`; `aws-0` is ready to take over ([switch the active cluster]({{< relref "/docs/maku-deployment/day-2.md#switch-the-active-cluster" >}})) |
| **Pinned Maku release** | Maku {{< maku-version >}}, at ai-native-ref tag `v4.1.52` |
| **Default harness** | OpenCode; OpenHands for a task labelled `harness:openhands` and for every run on a Gemini alias |
| **Default model** | `agent-default`: Z.ai GLM-5.4 on public data, Claude Opus 5.5 on internal data |
| **Reviewers and scoper** | `gemini-standard` (Gemini 4 Neon) on public data, in every workflow, on both clusters |
| **Model providers** | Public: Z.ai, Moonshot Kimi, Mistral, Vertex AI Gemini (keyless on both clouds). Internal: the Anthropic API |
| **Live merge policies** | `docs-links` on `Smana/cloud-native-ref`; every other binding runs in `shadow` |
| **Projects** | On: issues labelled `factory/project`, polled every 60 s |
| **Cluster tools** | On for triager runs on internal data: 31 read-only Flux, VictoriaMetrics and VictoriaLogs tools |
| **Tool-gateway guardrails** | On: Secret reads refused, secret-shaped output masked, 60 tool calls a minute per run |
| **Traces** | The factory, the broker's MCP servers, both agent gateways and the runs export through `agent-traces-collector` |
| **Slack** | The Slack App on the Events API; the broker verifies every signature |
| **Repository lessons** | On |
| **Upkeep routines** | The chart's seven starter routines are installed; the bound ones are listed below |

[Model and tool gateways]({{< relref "/docs/maku-deployment/gateways.md" >}}) explains the models,
the cluster tools and the guardrails.

### Served repositories {#repositories}

| Repository | Check egress and runtime | Routines and extras |
|---|---|---|
| `Smana/cloud-native-ref` | `pypi` | `docs-links` merges unattended; daily dead-links intake through the older `spec.schedules` |
| `Smana/ai-native-ref` | `golang`, `pypi` | Browser screenshots; `dead-links` (`draft`, daily) and `doc-drift` (`propose`, weekly) |
| `Smana/runlore` | GitHub only | — |
| `Smana/runlore-kb` | GitHub only | `kb-gaps` (`pr`, weekly) |
| `Smana/image-gallery` | `golang`; a loopback Postgres sidecar | — |
| `Smana/maku-agent-ready-demo` | `npm`, `node`, `maven`; `medium` runtime | — |
| `Smana/maku` | `golang` | — |
| `Smana/headlamp-crossplane-trace` | `npm`, `node`; `medium` runtime | Browser screenshots; `doc-drift` (`propose`, weekly) |

## Latest live validation {#latest-validation}

**Maku v0.62.0 to {{< maku-version >}}, on `gcp-0` on 2026-12-18 and 19.** The day's real work was read
back from the broker, its `/mcp` endpoint, the Web UI and GitHub. In the afternoon, a project with two
small tasks was started on purpose to exercise what that work had not. In the evening, each switch
the day's work left off was turned on for its test, then reverted:

| Pass | Result | Record |
|---|---|---|
| Room page (Now band, run view, rail), cluster tools in a triager run, run skills, approval after a requested revision, a budget stop continued from its saved branch, the recorded merge path and dollar spend, pull request evidence, the direct MCP connection | Pass | [Results](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md) |
| Projects, answering the scoper, editable queued notes, `maku approve`, **Steer now** from an MCP steer link | Pass | [Live tests](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md#live-tests) |
| `maku/config`, a held reviewer, a model trial, a policy demotion and the three policy alerts, the **Skills** tab and its outcomes, skill stop and resume, recommendations, `skill: generate`, `skill: remove`, the SkillSpector scan, the `kb-gaps` routine, enforced outputs and pushes (H2, H3) | Pass | [Evening tests](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md#evening-tests) |
| Routine event triggers; filtered reads (H4); readiness (H5) | Partial: the bindings loaded but none fired; the model's `forge_read` calls were refused as writes; readiness lacks only an injection drill | [Evening tests](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md#evening-tests) |
| On Maku v0.64.1: readable MCP refusals from the catalogue, the `machine-sent via maku` label, and a rail click that brings the run view into sight | Pass | [Re-checks](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md#re-checks-on-v0641) |

Fixed in v0.64.1 and awaiting a live occurrence: approval reuse, the 80 % wrap-up note in the room,
and `on: runlore` through the factory's API. Still without a live check: the tool-gateway
guardrails and call rate, a routine event trigger firing, withholding a low-trust author's text,
vouched stops, and agentgateway 1.8.1.

The last full pass is Maku `v0.59.0` and its release candidates, on `aws-0`, 2026-12-02 and
2026-12-03:

| Pass | Result | Record |
|---|---|---|
| Release candidates: Learning, H1 audit, routine ceilings, Default Spec slices, `report`, `plan-first` and `factory/review`, plan-mode coordination, Slack Events API, Web UI | Pass; one live plan omitted an issue's class | [Results](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02.md) |
| Residuals: auto-rebase, needs list, return brief, `maku why`, New task picker, bindings editor, signed Slack filing and push approval | Pass; a backtest defect, since fixed | [Residuals](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02-residuals.md) |
| Self-improving SRE loop, gap leg, and the `kb-gaps` routine's first run | Partial: the entry merged and was recalled, but verification rejected the recall | [Gap leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md) |
| Self-improving SRE loop, remediation leg | Partial: alert to merged agent fix and recovery; RunLore verification is not wired | [Remediation leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-remediation.md) |
| `runtime.size` and the `maven` and `node` profiles | `runtime.size` and `node` pass; the Java install was blocked, fixed in a later Maku release | [Side drill](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md#side-drill-runtimesize-and-the-mavennode-profiles) |

## Known limitations {#limitations}

- OpenCode cannot call Vertex AI through the gateway, so every Gemini run uses OpenHands (tracked in
  [maku#798](https://github.com/Smana/maku/issues/798)).
- RunLore's verification never starts on a merged agent fix (tracked in
  [maku#886](https://github.com/Smana/maku/issues/886)).
- RunLore's verify step rejects a correct recall when the cause is a paused Crossplane object or a
  suspended Flux object (tracked in [runlore#643](https://github.com/Smana/runlore/issues/643)).

## Self-hosted serving status {#serving-roadmap}

| Area | State | Reference |
|---|---|---|
| `ai-gateway` (Envoy AI Gateway + `tier-frontier`) | Active (`spec.suspend: false`), CPU-only | [AI Gateway]({{< relref "/docs/serving/ai-gateway.md" >}}) |
| `llm-platform` (vLLM on L4 spot GPUs, KEDA, Semantic Router) | Built and verified; ships suspended (`spec.suspend: true`) to avoid the 4-GPU always-warm cost floor | [Model serving]({{< relref "/docs/serving/_index.md" >}}), [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md" >}}) |
| Known serving gaps | `xplane-llamaguard3-1b` has no Semantic Router rule; 3 of 4 claims still use hand-written routes; the Inference Extension endpoint picker is off (mutually exclusive with LoRA canaries); Semantic Router decisions are not exported as metrics; `ai-gateway` serves neither Claude Code (`/v1/messages`) nor Codex (`/v1/responses`) | [Serving known gaps]({{< relref "/docs/serving/_index.md#known-gaps" >}}) |
| Serving next steps | Native GPU time-slicing (`--gpu-memory-utilization`) and `kvcached` once GPU sharing is justified | [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md#gpu-sharing" >}}) |

## Live validation runbooks {#runbooks}

Every capability Maku's [status page]({{< maku "status/" >}}) marks as proven live cites a runbook or
a results record in this repository. The [runbook index](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/README.md)
lists them all; the ones most often reused:

| Area | Runbook | Latest record |
|---|---|---|
| Gateway secrets, budgets and cost cross-check | [04](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/04-gateway-secrets-budgets.md) | — |
| Tool gateway and MCP live checks | [06](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/06-mcp.md) | — |
| End-to-end issue to pull request | [07](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/07-end-to-end.md) | — |
| v4 validation on AWS | [28](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/28-v4-aws-validation.md) | [2026-11-16](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-11-16.md) |
| Spot disruption recovery | [10](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/10-disruption.md) | — |
| Live auto-merge and revert breaker | [12](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/12-live-auto-merge-drill.md) | [2026-10-30](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-10-30.md) |
| Coding agents, RunLore, Slack | [19](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/19-factory-from-your-agent.md), [20](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/20-runlore-agent-to-agent.md), [22](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/22-slack.md) | [v0.59.0, 2026-12-02](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02.md) |
| Harness comparison | — | [Paired trial, 2026-11-26](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-harness-paired-trial-2026-11-26.md) |
| Gemini on Vertex AI | [30](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/30-gemini-live-comparison.md), [34](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/34-aws-0-vertex-federation.md) | [gcp-0, 2026-11-27](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-gemini-2026-11-27.md), [aws-0, 2026-12-01](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-01.md) |
| GitHub install window | [31](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/31-github-egress-drill.md) | [2026-11-27](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-github-egress-drill-2026-11-27.md) |
| Browser verification | [33](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/33-browser-verification.md) | — |
| Self-improving SRE loop | — | [Gap leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md), [remediation leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-remediation.md), 2026-12-03 |
