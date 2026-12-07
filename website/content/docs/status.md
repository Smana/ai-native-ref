---
title: Reference deployment status
aliases:
  - /docs/platform/ai-platform/status/
linkTitle: Status
weight: 60
description: "Active reference cluster, pinned Maku release, self-hosted serving posture, and live validation runbooks."
activeCluster: gcp-0
lastVerified: 2026-12-07
---

This page tracks the **reference deployment** on [Cloud Native Reference](https://cnref.ogenki.io/): which cluster currently owns intake, which Maku release is pinned on `main`, where self-hosted GPU serving stands, and where live validation logs live.

For **Maku product maturity, proven capabilities, and the v5 roadmap**, see [Maku › Status and roadmap]({{< maku "status/" >}}).

<span id="clusters"></span><span id="rebuild"></span><span id="roadmap"></span><span id="v2-roadmap"></span><span id="experimental"></span>

## Current deployment {#deployment}

- **Active:** `gcp-0` (pinned in `.github/agent-factory.yaml`; `aws-0` stays ready to swap via [Day-2 operations]({{< relref "/docs/maku-deployment/day-2.md#switch-the-active-cluster" >}})).
- **Pinned Maku release on `main`:** Maku {{< maku-version >}} since ai-native-ref `v4.1.25` ([#714](https://github.com/Smana/ai-native-ref/pull/714)); the current tag is `v4.1.26` (`tooling/base/agent-factory/helm-values-configmap.yaml`).
- **Default harness:** OpenCode since 2026-11-27 (OpenHands via `harness:openhands` or automatic fallback on Gemini/Vertex aliases).
- **Served repositories:** `Smana/cloud-native-ref`, `Smana/ai-native-ref` (with loopback `maku-browser` screenshots), `Smana/runlore-kb`, `Smana/runlore`, `Smana/image-gallery` (with loopback Postgres), and `Smana/maku-agent-ready-demo` (`npm`, `node` and `maven` egress, `runtime.size: medium`; [#710](https://github.com/Smana/ai-native-ref/pull/710)).
- **Public model providers:** Z.ai (`agent-default`), Moonshot Kimi, Mistral, and keyless Vertex AI Gemini (`gemini-standard`, `gemini-light` on both `aws-0` via EKS Pod Identity + AWS→GCP Workload Identity Federation and `gcp-0` via GKE Workload Identity).
- **Live unattended merge policies:** `docs-links` on `Smana/cloud-native-ref` only; all other policies run in `shadow`.
- **Upkeep routines:** the chart's seven starter `Routine` objects (`routines.uiWrite: false`); `dead-links` (`draft`) and `doc-drift` (`propose`) bound on `Smana/ai-native-ref`, and `kb-gaps` (`pr`, weekly) on `Smana/runlore-kb` ([#715](https://github.com/Smana/ai-native-ref/pull/715)).
- **Slack:** the Slack v5 App on the Events API (`transport: events`, the broker verifies signatures).
- **Repository lessons:** on (`learning.enabled: true` in the broker config).

## Latest live validation {#latest-validation}

Maku `v0.59.0-rc.1` to `rc.3` and `v0.59.0` on `aws-0`, 2026-12-02 and 2026-12-03:

| Pass | Result | Record |
|---|---|---|
| Release candidates: zero skew, Learning slices 1–2, H1 audit, routine ceilings, Default Spec slices, `report`/`plan-first`/`factory/review`, `plan`-mode coordination, Slack Events API, Web UI navigation and performance | Pass; one live plan omitted an issue's class | [Results (2026-12-02)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02.md) |
| Residuals: auto-rebase, needs list, return brief, `maku why`, New task picker, bindings editor, signed Slack filing, room-page push approval | Pass; backtest defect [maku#876](https://github.com/Smana/maku/issues/876) | [Residuals](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02-residuals.md) |
| Slack push approval from the signed card, after [maku#881](https://github.com/Smana/maku/pull/881) | Pass: the signed decision was approved and the run opened [#719](https://github.com/Smana/ai-native-ref/pull/719) | [maku#889](https://github.com/Smana/maku/pull/889) |
| Self-improving SRE loop, gap leg, and the `kb-gaps` routine's first run | Partial: the entry was merged and recalled (0.90), but verify rejected the recall ([runlore#643](https://github.com/Smana/runlore/issues/643)); the revised head got no merge decision ([maku#887](https://github.com/Smana/maku/issues/887)) | [Gap leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md) |
| Self-improving SRE loop, remediation leg | Partial: alert to merged agent fix and recovery; RunLore verification is not wired ([maku#886](https://github.com/Smana/maku/issues/886)) | [Remediation leg](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-remediation.md) |
| `runtime.size` and the `maven`/`node` profiles on `Smana/maku-agent-ready-demo` | `runtime.size` and `node` pass; the Java install was blocked, fixed by [maku#884](https://github.com/Smana/maku/pull/884) (after `v0.59.0`) | [Side drill](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md#side-drill-runtimesize-and-the-mavennode-profiles) |

## Self-hosted serving status {#serving-roadmap}

| Area | State | Reference |
|---|---|---|
| `ai-gateway` (Envoy AI Gateway + `tier-frontier`) | Active (`spec.suspend: false`), CPU-only | [AI Gateway]({{< relref "/docs/serving/ai-gateway.md" >}}) |
| `llm-platform` (vLLM on L4 spot GPUs, KEDA, Semantic Router) | Built and verified; ships suspended (`spec.suspend: true`) to avoid the 4-GPU always-warm cost floor | [Model serving]({{< relref "/docs/serving/_index.md" >}}), [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md" >}}) |
| Known serving gaps | `xplane-llamaguard3-1b` has no Semantic Router rule; 3 of 4 claims still use hand-written routes; Inference Extension endpoint picker is off (mutually exclusive with LoRA canaries); Semantic Router decisions are not yet exported as VictoriaMetrics series; Claude Code (`/v1/messages`) and Codex (`/v1/responses`) are not served by `ai-gateway` | [Serving known gaps]({{< relref "/docs/serving/_index.md#known-gaps" >}}) |
| Serving next steps | Native GPU time-slicing (`--gpu-memory-utilization`) and `kvcached` once GPU sharing is justified | [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md#gpu-sharing" >}}) |

## Live validation runbooks {#runbooks}

Every capability marked "Proven live" on [Maku › Status]({{< maku "status/" >}}) cites runbooks and session logs in this repository:

- [Runbook index](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/README.md)
- [04 · Gateway secrets, budgets, and cost cross-check](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/04-gateway-secrets-budgets.md)
- [07 · End-to-end issue-to-PR run](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/07-end-to-end.md) · [10 · Spot disruption recovery](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/10-disruption.md)
- [12 · Live auto-merge & revert breaker drill](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/12-live-auto-merge-drill.md) · [Results (2026-10-30)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-10-30.md)
- [19 · Coding agents](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/19-factory-from-your-agent.md) · [20 · RunLore agent-to-agent](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/20-runlore-agent-to-agent.md) · [22 · Slack](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/22-slack.md)
- [28 · v4 validation](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/28-v4-aws-validation.md) · [Results (2026-11-16)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-11-16.md)
- [Harness paired trial results (2026-11-26)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-harness-paired-trial-2026-11-26.md) · [30 · Gemini on Vertex](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-gcp-0-gemini-2026-11-27.md) · [31 · GitHub egress install window](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-github-egress-drill-2026-11-27.md) · [34 · AWS→GCP Vertex & aws-0 results (2026-12-01)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-01.md)
- [Maku v0.59.0 results (2026-12-02)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02.md) · [Residuals (2026-12-02)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-02-residuals.md) · [SRE loop gap leg (2026-12-03)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-gap.md) · [SRE loop remediation leg (2026-12-03)](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/results-aws-0-2026-12-03-sre-loop-remediation.md)
