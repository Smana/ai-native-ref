---
title: Models stop when idle, woken by a gateway metric with no hosted fallback
linkTitle: 0067 · Scale to zero
weight: 670
description: InferenceService claims scale to zero after an idle period, wake on agentgateway_requests_total through KEDA, and return HTTP 503 immediately while stopped instead of falling back to a hosted model.
lastVerified: 2026-12-26
---

**Status**: Accepted
**Date**: 2026-12-26
**Deciders**: Smana (Platform Owner)
**Related Spec**: [`InferenceService` slim design](https://github.com/Smana/ai-native-ref/blob/main/docs/superpowers/specs/2026-12-25-inferenceservice-slim-design.md)

---

## Context

Previously, `InferenceService` claims kept `scaling.minReplicas: 1` because KEDA scaled only on
vLLM's own metrics. At zero replicas those metrics disappear, so a stopped model could never wake
itself. Keeping a GPU warm around the clock costs money even when nobody sends a request.

Two questions follow once a model can stop:

1. **What wakes it**: vLLM cannot emit traffic metrics while scaled to zero, so the wake signal
   must come from the gateway in front of it.
2. **What happens to the request that arrives while it is stopped**: hold the request, redirect it
   to a hosted provider, or fail fast with HTTP 503.

---

## Decision Drivers

- **Pay for GPUs only while used**: idle models release their pod and let the node scale down.
- **Data boundary clarity**: never silently send a prompt to a third-party hosted provider when the
  caller explicitly requested a self-hosted model.
- **Minimal moving parts**: reuse `agentgateway` and KEDA, without adding a custom request-buffering
  proxy or queue in front of vLLM.
- **Operator control**: allow pinning a model on or off without changing the claim manifest.

---

## Considered Options

### Option 1: Always warm (`minReplicas: 1`)

Keep the GPU node and vLLM pod running continuously.

**Pros**:
- Zero cold-start wait on the first request.

**Cons**:
- Continuous GPU spend while idle, disproportionate for a single-model reference deployment with
  bursty interactive use.

### Option 2: Scale to zero with automatic hosted fallback

Return an answer from a hosted provider (`tier-frontier`) while the self-hosted model starts.

**Pros**:
- The caller gets an answer immediately during cold start.

**Cons**:
- Silently crosses the trust boundary: a prompt meant for a self-hosted model leaves the cluster
  for a provider the caller did not choose.
- Masks cold-start failures and hides real GPU demand.

### Option 3: Scale to zero with gateway request buffering

Hold incoming HTTP requests at the gateway until the vLLM pod becomes ready.

**Pros**:
- Transparent to clients that do not retry 503 responses.

**Cons**:
- Not supported as a built-in feature of `agentgateway`. Adding a custom buffering proxy puts new
  code in the data path of every request and risks long-lived client timeouts during GPU startup.

### Option 4: Scale to zero on `agentgateway_requests_total`, stop after idle, immediate 503

Default `scaling.minReplicas` to `0` and `scaling.idleSeconds` to `1800` (30 minutes). Wire two
KEDA triggers on the claim's `ScaledObject`:

- **Wake trigger**: requests in the last 2 minutes on `agentgateway_requests_total`, matched by
  the model's `backend` label.
- **Busy trigger**: `vllm:num_requests_running + vllm:num_requests_waiting` for the model, keeping
  it up during long answers and scaling out when `maxReplicas > 1`.

While stopped, `ai-gateway` returns HTTP `503` immediately with no retry and no fallback. Clients
or operators retry (or use `scripts/ops/wake-model.sh`, once added) until the model answers.

**Pros**:
- GPU nodes run only when traffic arrives, and release after 30 minutes without traffic.
- Strict data boundary: choosing a self-hosted model never redirects a prompt to a hosted API.
- Uses existing KEDA and `agentgateway` metrics with no extra component in the data path.
- `GET /v1/models` still lists stopped models because they can be woken.

**Cons**:
- Callers pay a cold-start wait on the first request after an idle period.
- Clients must retry `503` (or wake the model first).

---

## Decision Outcome

**Chosen option**: **Option 4 — Scale to zero on `agentgateway_requests_total`, stop after idle,
immediate 503.**

**Rationale**: `agentgateway_requests_total` records failed requests to a stopped backend with the
model's real `backend` label, making it a reliable wake signal. By contrast,
`agentgateway_gen_ai_server_request_duration` labels failed requests as `_OTHER` and cannot tell
KEDA which model to wake.

Failing immediately with `503` keeps the trust boundary explicit and leaves the choice to retry
elsewhere with the caller.

---

## Consequences

### Positive

- Stopped models are healthy: Crossplane reports `Ready` when objects are accepted, and a separate
  `Serving` condition reports `Stopped`, `Starting`, or `Available`.
- Flux health checks stay green while a model is stopped.
- Operators can pin a model on or off without editing the claim using KEDA's
  `autoscaling.keda.sh/paused-replicas` annotation (`"1"`, `"0"`, or removed for automatic).

### Negative

- **Cold starts**: the first request after idle triggers GPU node provisioning, image pull, and
  vLLM load and compile before serving succeeds.
- **Client retry responsibility**: callers must retry `503` responses or wake the model ahead of
  interactive work.
- **Separate failure alert**: because a stopped claim stays `Ready`, the composition adds the
  `InferenceServiceNotStarting` alert (fires when a requested pod is not available after 20
  minutes).

### Neutral

Known edge cases of the metric-based wake trigger:

- Creating a claim starts one pod briefly until KEDA scales replicas to zero.
- Ten or more first requests within one 30-second scrape, on a gateway that never served the model,
  can miss the increase check; the next request wakes the model.
- If the metrics store loses its data, a model with fewer than ten requests on record may start
  once.

**Trigger to revisit this ADR**:
- The measured cold start is not acceptable for interactive coding workflows.
- `agentgateway` gains native request holding while a backend scales from zero.

---

## References

- [`InferenceService` slim design](https://github.com/Smana/ai-native-ref/blob/main/docs/superpowers/specs/2026-12-25-inferenceservice-slim-design.md)
- [Self-hosted serving overview](https://github.com/Smana/ai-native-ref/blob/main/docs/superpowers/specs/2026-12-25-self-hosted-serving-overview.md)
- [ADR-0066]({{< relref "/docs/decisions/0066-one-gateway-technology-for-serving-and-agents.md" >}}) —
  One gateway technology for serving and agents
