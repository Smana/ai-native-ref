---
title: Documentation
weight: 1
description: "Self-hosted GPU model serving and the Cloud Native Reference deployment of Maku, shipped as one signed Flux artifact."
lastVerified: 2026-12-18
---

This site documents `Smana/ai-native-ref`: the manifests the host's three umbrella Kustomizations (`ai-gateway`, `llm-platform`, `agent-platform`) deploy onto [Cloud Native Reference](https://cnref.ogenki.io/).

For Maku's product documentation (laptop quickstart, core workflow handbook, architecture, install on any Kubernetes cluster, operations, reference and product ADRs), visit **[maku.build](https://maku.build/)**.

{{< cards >}}
  {{< card link="serving/" title="Model serving" icon="chip" subtitle="vLLM on L4 spot GPUs, KEDA autoscaling, Envoy AI Gateway, Semantic Router, coding clients, and telemetry." >}}
  {{< card link="maku-deployment/" title="Maku on CNR" icon="cog" subtitle="How ai-native-ref wires Maku onto Cloud Native Reference: host seams, model and tool gateways, Day-2 operations." >}}
  {{< card link="reference/" title="Reference & host contract" icon="link" subtitle="The InferenceService claim and the Cloud Native Reference host contract." >}}
  {{< card link="decisions/" title="Decisions" icon="scale" subtitle="The 7 serving and host-deployment ADRs (Maku's product ADRs live on maku.build)." >}}
  {{< card link="status/" title="Reference deployment status" icon="map" subtitle="Active cluster, pinned Maku release, served repositories, serving status, and live validation." >}}
{{< /cards >}}
