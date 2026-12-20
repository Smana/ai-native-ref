---
title: Reference deployment status
aliases:
  - /docs/platform/ai-platform/status/
linkTitle: Status
weight: 60
description: "Active reference cluster, pinned Maku release, served repositories, deployed capabilities, known limitations, and roadmap."
activeCluster: aws-0
lastVerified: 2026-12-20
---

This page tracks the **reference deployment** on [Cloud Native Reference](https://cnref.ogenki.io/):
the active cluster, pinned Maku release, served repositories, deployed capabilities, known
limitations, and near-term roadmap.

For **Maku product maturity and its roadmap**, see [Maku › Status and roadmap]({{< maku "status/" >}}).

<span id="clusters"></span><span id="rebuild"></span><span id="roadmap"></span><span id="v2-roadmap"></span><span id="experimental"></span>

## Current Cluster Status {#deployment}

| Item | State |
|---|---|
| **Active cluster** | `aws-0`, pinned in `.github/agent-factory.yaml`; `gcp-0` is warm standby ([switch the active cluster]({{< relref "/docs/maku-deployment/day-2.md#switch-the-active-cluster" >}})) |
| **Pinned Maku release** | Maku `{{< maku-version >}}` |
| **Default sandbox runtime** | Agent Substrate (`gVisor` + `microvm`) with default-deny Cilium egress |
| **Default harness** | OpenCode; OpenHands for tasks labelled `harness:openhands` and for Gemini aliases |
| **Default models** | `agent-default`: Z.ai GLM-5.4 (public), Claude Opus 5.5 (internal); `gemini-standard` (Gemini 4 Neon) for scoper and reviewers |
| **Model providers** | Public: Z.ai, Moonshot Kimi, Mistral, Vertex AI Gemini (keyless on both clouds). Internal: Anthropic API |

### Served repositories {#repositories}

| Repository | Check egress & runtime | Routines & extras |
|---|---|---|
| `Smana/cloud-native-ref` | `pypi` | `docs-links` merges unattended; daily dead-links intake via `spec.schedules` |
| `Smana/ai-native-ref` | `golang`, `pypi` | Browser screenshots; `dead-links` (`draft`, daily), `doc-drift` (`propose`, weekly) |
| `Smana/runlore` | GitHub only | — |
| `Smana/runlore-kb` | GitHub only | `kb-gaps` (`pr`, weekly) |
| `Smana/image-gallery` | `golang`; loopback Postgres sidecar | — |
| `Smana/maku-agent-ready-demo` | `npm`, `node`, `maven`; `medium` runtime | — |
| `Smana/maku` | `golang` | — |
| `Smana/headlamp-crossplane-trace` | `npm`, `node`; `medium` runtime | Browser screenshots; `doc-drift` (`propose`, weekly) |

### Latest live validation {#latest-validation}

- **Maku v0.62.0 – {{< maku-version >}} (`gcp-0`, 2026-12-18/19):**
  [Results & live tests](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md)
  covering rooms, cluster tools, skills, projects, steer/approve flows, hardening (H2/H3), and
  [v0.64.1 re-checks](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-2026-12-18.md#re-checks-on-v0641).
- **Maku v0.59.0 full pass (`aws-0`, 2026-12-02/03):**
  [Results](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02.md),
  [Residuals](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02-residuals.md),
  and SRE loop ([gap leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md),
  [remediation leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-remediation.md)).
- **Runbook index:** all reusable drills and historical validation records live in the
  [validation runbook index](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/README.md).

## Capabilities {#capabilities}

### Runtime & Sandboxing

| Capability | State | Notes |
|---|---|---|
| **Agent Substrate** | Active | Default sandbox runtime (`gVisor` + `microvm`) on dedicated spot pools with default-deny Cilium egress |
| **Harnesses** | Active | OpenCode default; OpenHands via `harness:openhands` and for Gemini aliases |
| **Sidecars** | Active | Opt-in browser screenshot sidecar and loopback service sidecars (e.g. Postgres) |

### Intake, Planning & Interfaces

| Capability | State | Notes |
|---|---|---|
| **GitHub intake & Projects** | Active | `factory/ready` tasks, `factory/project` multi-task projects (polled every 60 s), single-owner fence |
| **Workflows & outcomes** | Active | `standard`, `careful`, `thorough`; `change`, `plan-first`, `review`, `report` |
| **Rooms, CLI & MCP** | Active | Collaboration rooms on `maku-broker` (Web UI, `maku` CLI, direct `/mcp` endpoint) |
| **Slack App** | Active | Events API with broker signature verification |

### Model & Tool Gateways

| Capability | State | Notes |
|---|---|---|
| **Model gateway** | Active | Dual `agentgateway` listeners (public vs. internal data classes) with token budgets ([Gateways]({{< relref "/docs/maku-deployment/gateways.md" >}})) |
| **Cluster tools** | Active | 31 read-only Flux, VictoriaMetrics, and VictoriaLogs tools for triager runs on internal data |
| **Tool-gateway guardrails** | Active | Secret reads refused, secret-shaped output masked, 60 tool calls/min per run |

### Delivery, Learning & Governance

| Capability | State | Notes |
|---|---|---|
| **Merge policies** | Active | `maku/merge-gate` (`docs-links` live on `Smana/cloud-native-ref`; all other bindings in `shadow`) |
| **Upkeep routines** | Active | Seven starter routines installed; per-repository bindings managed in Git |
| **Repository lessons & skills** | Active | Lessons recalled into briefs; run skills validated with SkillSpector security scanning |

### Observability & Self-Hosted Serving {#serving-roadmap}

| Area | State | Reference |
|---|---|---|
| **Traces & metrics** | Active | Factory, broker MCP servers, both agent gateways, and runs export via `agent-traces-collector` to the Victoria stack |
| **`ai-gateway`** | Active | Envoy AI Gateway + `tier-frontier` (`spec.suspend: false`), CPU-only ([AI Gateway]({{< relref "/docs/serving/ai-gateway.md" >}})) |
| **`llm-platform`** | Built & verified | vLLM on L4 spot GPUs, KEDA, Semantic Router; ships suspended (`spec.suspend: true`) to avoid the 4-GPU always-warm cost floor ([Model serving]({{< relref "/docs/serving/_index.md" >}}), [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md" >}})) |
| **Known serving gaps** | Open | `xplane-llamaguard3-1b` has no Semantic Router rule; 3 of 4 claims still use hand-written routes; Inference Extension endpoint picker is off (mutually exclusive with LoRA canaries); Semantic Router decisions are not exported as metrics; `ai-gateway` serves neither Claude Code (`/v1/messages`) nor Codex (`/v1/responses`) ([Serving known gaps]({{< relref "/docs/serving/_index.md#known-gaps" >}})) |

## Known Limitations {#limitations}

- OpenCode cannot call Vertex AI through the gateway, so every Gemini run uses OpenHands (tracked in
  [maku#798](https://github.com/Smana/maku/issues/798)).
- RunLore's verification never starts on a merged agent fix (tracked in
  [maku#886](https://github.com/Smana/maku/issues/886)).
- RunLore's verify step rejects a correct recall when the cause is a paused Crossplane object or a
  suspended Flux object (tracked in [runlore#643](https://github.com/Smana/runlore/issues/643)).

## Future Roadmap {#future-roadmap}

- **Live-verification coverage:** exercise tool-gateway guardrails and call-rate limits, routine
  event triggers, filtered reads (H4), readiness injection drill (H5), low-trust author withholding,
  vouched stops, approval reuse, and `on: runlore` via the factory API.
- **Self-hosted GPU efficiency:** adopt native GPU time-slicing (`--gpu-memory-utilization`) and
  `kvcached` once GPU sharing is justified ([Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md#gpu-sharing" >}})),
  export Semantic Router metrics, and replace remaining hand-written routes.
- **Coding-client protocol parity:** add Anthropic Messages (`/v1/messages`) and OpenAI Responses
  (`/v1/responses`) support on `ai-gateway`, and enable Vertex AI for OpenCode.
- **Closed-loop SRE verification:** wire RunLore post-merge verification to merged agent fixes and
  handle paused Crossplane / suspended Flux causes cleanly.
