---
title: Observability
linkTitle: Observability
aliases:
  - /docs/operate/observability/
  - /docs/platform/ai-platform/observability/
weight: 40
diataxis: explanation
description: "How serving and Maku signals wire into Cloud Native Reference's shared VictoriaMetrics, VictoriaLogs, VictoriaTraces, and Grafana stack."
lastVerified: 2026-12-18
---

Self-hosted model serving and Maku both report into Cloud Native Reference's shared Victoria stack and Grafana: nothing here runs a second telemetry pipeline. You watch serving per model and Maku per run, and every Maku trace passes one metadata-only gate first.

```mermaid
flowchart LR
  subgraph serving["Serving"]
    V["vLLM pods<br/>vllm:* metrics"]
    AIG["ai-gateway extproc<br/>gen_ai_* metrics"]
  end
  subgraph maku["Maku (agent-platform)"]
    KSM["kube-state-metrics<br/>Maku objects' state"]
    GW["Model and tool gateways<br/>access log · metrics · spans"]
    RUN["Agent runs<br/>spans · step log"]
    FAC["Factory<br/>one span per task"]
    BRK["Broker MCP servers<br/>one span per call"]
  end
  COL["agent-traces-collector<br/>metadata only"]
  subgraph stores["Shared Victoria stack"]
    VM[("VictoriaMetrics")]
    VL[("VictoriaLogs")]
    VT[("VictoriaTraces")]
  end
  KEDA["KEDA<br/>three triggers"]
  G["Grafana"]
  V --> VM
  AIG --> VM
  KSM --> VM
  GW --> VM
  GW --> VL
  RUN -->|step log| VL
  GW --> COL
  RUN --> COL
  FAC --> COL
  BRK --> COL
  COL --> VT
  VM --> KEDA
  VM --> G
  VL --> G
  VT --> G
```

## Serving telemetry {#serving}

| Signal | Source | Read it in |
|---|---|---|
| Engine metrics | Each vLLM pod's `/metrics` on port 8000 (`vllm:*` labelled by `model_name`), scraped by the `VMServiceScrape` each claim renders (`30s` interval) | *LLM Platform — Self-hosted vLLM Fleet*: replicas, queue depth, throughput, TTFT and decode latency, GPU KV-cache usage, prefix-cache hit rate |
| Gateway metrics | The AI Gateway extproc's `/metrics` on port 1064 (`gen_ai_*` OTel semantic conventions) | *LLM Gateway — Envoy AI Gateway GenAI Telemetry*: token spend per model, base-vs-canary attribution, TTFT and decode latency |
| Autoscaling | KEDA's three triggers query the same `vllm:*` series every 15 s | [Autoscaling & GPUs]({{< relref "/docs/serving/autoscaling-and-gpu.md" >}}) |

Both dashboards live in Grafana folder `llm` (`apps/base/ai/llm/grafana-folder.yaml`), created once `llm-platform` is resumed.

**Serving alerts** are lagging signals, deliberately not scale triggers:

| File | Alerts |
|---|---|
| `apps/base/ai/llm/vmrule-llm-slo.yaml` | Sustained queue depth, TTFT breached, replica scaled to zero, missing `gen_ai` telemetry, scrape down, high error rate, canary regressions |
| `apps/base/ai/llm/vmrule-ai-fleet.yaml` | Fleet abort rate, Semantic Router down, Promptfoo regression and staleness |

## Shared Victoria wiring for Maku {#agents}

On this host, Maku's chart owns the product dashboards and alerts; ai-native-ref wires them into the same Victoria stack:

| Signal | Manifest path on this host |
|---|---|
| Seven chart dashboards as Grafana `configMapRef` objects, plus the inline Agents node-pool page | `observability/base/agent-platform/` |
| Chart dashboard and product-rule values, and the rooms URL dashboards link to (`maku.broker.publicURL`) | `tooling/base/agent-factory/helm-values-configmap.yaml` |
| Four platform-owned alert rules | `observability/base/agent-platform/vmrule-platform.yaml` |
| Upstream `agentgateway_*` metric names and Maku's `job` labels, without relabelling | `infrastructure/base/agent-gateway/vmpodscrape.yaml` |

### Traces {#traces}

Every Maku span reaches VictoriaTraces through one gate, `agent-traces-collector`
(`observability/base/agent-platform/agent-traces-collector.yaml`). It keeps metadata only: an
allowlist drops every attribute that is not metadata, and a run's id comes from the sending pod's
label, never from the span, so one run cannot pose as another.

| Sender | What it traces | Where it is switched on |
|---|---|---|
| Agent runs | The harness's spans, as OTLP over HTTP | The run pod, which may reach the collector's `/v1/traces` only |
| Factory | One root span per task | `tracing` in `tooling/base/agent-factory/helm-values-configmap.yaml` |
| Broker | One span per call to its two MCP servers | `tracing` in `infrastructure/base/room-broker/config.yaml` |
| Model gateway | One span per model call | `tracing` in `infrastructure/base/agent-gateway/model-gateway/helmrelease.yaml` |
| Tool gateway | One span per tool call | `infrastructure/base/agent-gateway/policy-frontend.yaml` |

A run sends its trace context with each cluster-tool call, so the tool gateway's spans join the run's
trace in Grafana.

Full Maku metric definitions, alert runbooks, and standalone observability setup live on Maku's documentation site: [Install › Observability]({{< maku "install/observability/" >}}), [Reference › Metrics]({{< maku "reference/metrics/" >}}), and [Reference › Alerts]({{< maku "reference/alerts/" >}}).
