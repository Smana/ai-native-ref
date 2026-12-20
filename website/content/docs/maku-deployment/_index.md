---
title: Maku on Cloud Native Ref
linkTitle: Maku on CNR
weight: 30
diataxis: values
description: "How ai-native-ref deploys Maku through the agent-platform Flux umbrella on Cloud Native Reference: the host seams it pins and the features it switches on."
lastVerified: 2026-12-18
---

This repository runs [Maku](https://maku.build/) on [Cloud Native Reference](https://cnref.ogenki.io/)
as the `agent-platform` Flux umbrella: Maku's own charts, wired to the host's identity, database,
network, secrets and telemetry. This page lists what the host decides. For the product, read Maku's
[Core workflow]({{< maku "use/workflow/" >}}), [Install]({{< maku "install/" >}}) and
[Operate]({{< maku "operate/" >}}) guides.

## Host seams pinned here {#seams}

| Seam | Choice on this host | Manifest path |
|---|---|---|
| **Flux umbrella** | Maku's charts and images, pinned by digest | `tooling/base/agent-factory/`, `infrastructure/base/room-broker/` |
| **Database** | CloudNativePG `xplane-rooms`, WAL archived to object storage | `infrastructure/base/room-broker/sqlinstance.yaml` |
| **Identity & exposure** | ZITADEL OIDC behind `oauth2-proxy` on the Tailscale Gateway | `infrastructure/base/room-broker/config.yaml` |
| **Model gateway** | `agentgateway`, one listener per data class, token budgets | `infrastructure/base/agent-gateway/model-gateway/` |
| **Tool gateway** | `agentgateway`, read-only cluster tools for triager runs | `infrastructure/base/agent-gateway/` |
| **Secrets** | A dedicated OpenBao `agents` mount | `security/base/agent-secrets/` |
| **Sandbox runtime** | Agent Substrate (`gVisor` + `microvm`) on dedicated spot pools, default-deny Cilium egress | `infrastructure/base/runtimeclass-gvisor/`, `infrastructure/base/room-broker/helmrelease.yaml` |
| **Observability** | Maku's dashboards and alerts on the shared Victoria stack | `observability/base/agent-platform/` |

The two gateways have their own page: [Model and tool gateways]({{< relref "/docs/maku-deployment/gateways.md" >}}).

## Features switched on {#policies}

| Feature | Setting on this host | Maku guide |
|---|---|---|
| **Workflows** | `standard` by default, `careful` on step-up, `thorough` by label | [Workflows]({{< maku "concepts/factory/#the-shipped-workflows" >}}) |
| **Outcomes** | A change, a plan first, a review, or findings only | [Core workflow]({{< maku "use/workflow/" >}}) |
| **Merge policies** | The chart's catalog plus five custom classes; a binding starts in `shadow` | [Merge policies]({{< maku "use/automation/merge-policies/" >}}) |
| **Upkeep routines** | The chart's seven starter routines, bound per repository in git | [Upkeep routines]({{< maku "use/automation/upkeep-routines/" >}}) |
| **Projects** | An issue labelled `factory/project` becomes a project | [Projects]({{< maku "use/repositories/projects/" >}}) |
| **Repository lessons** | Stored with the rooms, recalled into briefs | [Lessons]({{< maku "use/learning/lessons/" >}}) |
| **Slack** | Events API; the broker verifies every signature | [Slack]({{< maku "use/interfaces/slack/" >}}) |
| **Single-owner fence** | `.github/agent-factory.yaml` names the one acting cluster | [Day-2 operations]({{< relref "/docs/maku-deployment/day-2.md#switch-the-active-cluster" >}}) |

Served repositories, `live` bindings and bound routines are on the
[status page]({{< relref "/docs/status.md#deployment" >}}); their manifests are in
`tooling/base/agent-factory/resources/`.

## Operating this deployment {#operate}

{{< cards >}}
  {{< card link="gateways/" title="Model and tool gateways" icon="switch-horizontal" subtitle="Providers per data class, models per role, cluster tools and guardrails." >}}
  {{< card link="day-2/" title="Day-2 operations" icon="shield-check" subtitle="Kill switch, upgrades, restores and switching the active cluster." >}}
  {{< card link="/docs/reference/host-contract/" title="Host contract" icon="link" subtitle="What Cloud Native Reference guarantees and how to resume the umbrellas." >}}
  {{< card link="/docs/status/" title="Reference deployment status" icon="map" subtitle="Active cluster, pinned release, served repositories, live validation." >}}
{{< /cards >}}
