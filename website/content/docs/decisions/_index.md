---
title: Decisions
weight: 70
description: "Architecture decision records for self-hosted model serving and the Cloud Native Reference deployment (0003–0067)."
lastVerified: 2026-12-26
---

This section holds the **9 architecture decision records** that govern self-hosted GPU model serving and this repository's host integration with [Cloud Native Reference](https://cnref.ogenki.io/docs/decisions/).

The **Maku product ADRs**, `0041` onwards except the ones below, live on [maku.build](https://maku.build/docs/decisions/) under their original numbers. Host infrastructure decisions (Flux, Cilium, OpenBao, cloud IAM) stay on [cnref.ogenki.io](https://cnref.ogenki.io/docs/decisions/).

## Serving and host-deployment records

| ADR | Title | Status | Date |
|-----|-------|--------|------|
| [0003]({{< relref "/docs/decisions/0003-vllm-production-stack-over-kserve.md" >}}) | Use vLLM Production Stack over KServe + llm-d for v1 LLM Platform | Superseded (plain vLLM Deployment, Dec 2026) | 2026-04-30 |
| [0004]({{< relref "/docs/decisions/0004-amazon-s3-files-for-model-weights-storage.md" >}}) | Use Amazon S3 Files for LLM Model Weights Storage | Superseded (signed OCI weights images) | 2026-05-01 |
| [0021]({{< relref "/docs/decisions/0021-gcs-fuse-for-model-weights-on-gcp.md" >}}) | Cloud Storage FUSE for LLM model weights on GCP | Superseded (signed OCI weights images) | 2026-08-26 |
| [0046]({{< relref "/docs/decisions/0046-frontier-providers-zai-and-bedrock.md" >}}) | Frontier models through Z.ai and keyless Anthropic per cloud (Bedrock on aws-0, Vertex on gcp-0) | Partly superseded by [0054]({{< relref "/docs/decisions/0054-agent-model-providers-anthropic-direct.md" >}}): internal-data provider only | 2026-09-25 |
| 0047 | Reserved, not yet written: how a request's complexity is classified for routing (SP4) | Reserved | — |
| [0050]({{< relref "/docs/decisions/0050-token-budgets-envoy-gateway-rate-limit.md" >}}) | Token budgets on Envoy Gateway's global rate limit, costed from response metadata | Partly superseded by [ADR-0053](https://maku.build/docs/decisions/0053-agent-router-on-agentgateway/) (agent router) and [0066]({{< relref "/docs/decisions/0066-one-gateway-technology-for-serving-and-agents.md" >}}) (`ai-gateway`) | 2026-09-25 |
| [0054]({{< relref "/docs/decisions/0054-agent-model-providers-anthropic-direct.md" >}}) | Internal agent work calls the Anthropic API directly; public work stays on Z.ai, with OpenRouter optional | Accepted | 2026-10-01 |
| [0057]({{< relref "/docs/decisions/0057-ai-platform-own-repository.md" >}}) | The AI platform moves to its own repository, consumed by cloud-native-ref as a pinned artifact | Accepted | 2026-10-12 |
| [0066]({{< relref "/docs/decisions/0066-one-gateway-technology-for-serving-and-agents.md" >}}) | One gateway technology for serving and agents | Accepted | 2026-12-26 |
| [0067]({{< relref "/docs/decisions/0067-scale-to-zero-on-gateway-metric-without-fallback.md" >}}) | Models stop when idle, woken by a gateway metric with no hosted fallback | Accepted | 2026-12-26 |
