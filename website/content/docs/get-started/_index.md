---
title: Get started
aliases:
  - /docs/platform/
  - /docs/platform/ai-platform/
linkTitle: Get started
weight: 10
description: "Deploy self-hosted GPU model serving and the Maku reference deployment onto a Cloud Native Reference cluster."
lastVerified: 2026-12-18
diataxis: tutorial
---

In this tutorial you turn the AI platform on in a [Cloud Native Reference](https://cnref.ogenki.io/)
cluster, send a first model request through `ai-gateway`, and hand Maku a first task. The platform
has two halves in one signed GitOps artifact:

- **Model serving** runs open-weights vLLM models on cluster GPUs behind Envoy AI Gateway
  (`ai-gateway` and `llm-platform`).
- **Maku on Cloud Native Ref** deploys [Maku](https://maku.build/), the open-source software factory
  (`agent-platform`), wired to the host's ZITADEL, CloudNativePG, Cilium, OpenBao and Victoria stack.

![The AI Platform in one view: developers and coding clients reach ai-gateway over the tailnet to vLLM models on L4 GPUs scaled by KEDA; Maku runs OpenCode agents in Agent Substrate sandboxes (gVisor and microVM) that reach models and cluster tools through the agent gateways, watched in rooms. Both halves report to the Victoria stack](/images/diagrams/ai-platform-1.svg)

*Source: [`docs/architecture/ai-platform.drawio`](https://github.com/Smana/ai-native-ref/blob/main/docs/architecture/ai-platform.drawio), page 1.*

{{< callout type="info" >}}
Running Maku on your laptop or on your own Kubernetes cluster, without Cloud Native Reference? Start
on [maku.build](https://maku.build/) instead: the
[laptop quickstart]({{< maku "get-started/quickstart/" >}}) takes 15 minutes, and
[Install]({{< maku "install/" >}}) covers any cluster.
{{< /callout >}}

## Before you start {#prerequisites}

- A Cloud Native Reference cluster built from a host commit this repository supports (`HOST_REF`
  names the one `task check` tests), with `kubectl` and `flux` pointed at it.
- A Tailscale client on the tailnet the host's private Gateway serves.
- For Maku: the GitHub Apps, model provider keys and Slack tokens seeded in the OpenBao `agents`
  mount, as [runbook 00](https://github.com/Smana/ai-native-ref/blob/main/docs/runbooks/agent-factory/README.md#runbook-00-one-time-cluster-setup)
  lists.

## Deploy on Cloud Native Reference {#path}

{{% steps %}}

### Read the host contract

The [host contract]({{< relref "/docs/reference/host-contract.md" >}}) lists what the cluster must
provide: Gateways, namespaces, OpenBao mounts, CloudNativePG and the Victoria stack. Every item there
is something a later step relies on.

### Turn on the gateway layer

Resume the source and the CPU-only `ai-gateway` umbrella, then wait until Flux reports it ready:

```bash
flux resume source oci ai-native-ref -n flux-system
flux resume kustomization ai-gateway -n flux-system
flux get kustomizations ai-gateway -n flux-system
```

### Send a first request

Read an API key as [Coding clients]({{< relref "/docs/serving/coding-clients.md#authentication" >}})
shows, then ask `ai-gateway` for its frontier model. It needs no GPU, so it answers before any
self-hosted model exists. Replace the host with your cluster's:

```bash
curl -sS https://llm.<your-domain>/v1/chat/completions \
  -H "Authorization: Bearer $OPENAI_API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model": "tier-frontier", "messages": [{"role": "user", "content": "Say hello."}]}'
```

### Turn on Maku

Resume `agent-platform` and check that the room broker, the factory and both agent gateways run:

```bash
flux resume kustomization agent-platform -n flux-system
kubectl get pods -n agent-system
kubectl get pods -n agent-gateway
```

### Hand Maku a first task

Pick a repository the factory serves: its `Repository` object is in
`tooling/base/agent-factory/resources/`, and its `.github/agent-factory.yaml` names this cluster.
Open a small, well-defined issue there and add the `factory/ready` label. Maku opens a room you can
watch, and a pull request when the work is done. Maku's
[first-task guide]({{< maku "use/workflow/your-first-task/" >}}) walks through every entry point,
from Slack to your coding agent.

{{% /steps %}}

GPU models stay off until you release their gates. [Turning it on]({{< relref "/docs/serving/_index.md#turning-it-on" >}})
explains each one and checks the GPU quota first.

## Next steps {#next-steps}

{{< cards >}}
  {{< card link="/docs/serving/" title="Model serving" icon="chip" subtitle="vLLM on L4 spot GPUs, KEDA autoscaling, Envoy AI Gateway, Semantic Router, and coding clients." >}}
  {{< card link="/docs/maku-deployment/" title="Maku on CNR" icon="cog" subtitle="Host seams, model and tool gateways, and Day-2 operations for Maku on Cloud Native Reference." >}}
  {{< card link="/docs/serving/coding-clients/" title="Coding clients" icon="terminal" subtitle="Point OpenCode, Continue, Copilot CLI or OpenWebUI at ai-gateway." >}}
  {{< card link="/docs/status/" title="Reference deployment status" icon="map" subtitle="Active cluster, pinned Maku release, served repositories, and live validation." >}}
{{< /cards >}}
