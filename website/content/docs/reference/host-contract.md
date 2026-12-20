---
title: Host contract
aliases:
  - /docs/host-contract/
weight: 30
description: What cloud-native-ref guarantees the AI platform, and what the AI platform guarantees back.
lastVerified: 2026-12-20
diataxis: reference
---

The AI platform runs on a cluster built by
[Cloud Native Reference](https://cnref.ogenki.io/), which pulls this repository as one signed,
digest-pinned `OCIRepository` (`ai-native-ref` in `flux-system`, suspended until a cluster opts in).
What each side may rely on is the versioned
[host contract](https://github.com/Smana/ai-native-ref/blob/main/HOST-CONTRACT.md), tested against
the host commit in `HOST_REF`. Changing an item is a breaking change for both repositories: it lands
with a contract version bump and a note in each.

## How the host applies the platform {#opt-in}

```mermaid
flowchart TB
  src["OCIRepository ai-native-ref<br/>signed, pinned by digest"]
  subgraph umbrellas["Flux umbrellas"]
    aig["ai-gateway<br/>CPU only"]
    llm["llm-platform<br/>GPU models"]
    agp["agent-platform<br/>Maku"]
  end
  host["Host Kustomizations<br/>crds · security · observability"]
  src --> aig
  src --> llm
  src --> agp
  llm -.->|waits for| aig
  agp -.->|waits for| aig
  umbrellas -.->|"children depend on"| host
```

The source and all three umbrellas ship `suspend: true`, so a default host deploy never fetches this
artifact. Each umbrella renders `clusters/<cluster>-<umbrella>/`, and both `llm-platform` and
`agent-platform` wait for `ai-gateway`. To turn the platform on, run from the host:

```bash
flux resume source oci ai-native-ref -n flux-system
flux resume kustomization ai-gateway -n flux-system
flux resume kustomization agent-platform -n flux-system
flux resume kustomization llm-platform -n flux-system   # once GPU quota is ready
```

## What the host guarantees {#host}

| Section | What the platform may rely on |
|---|---|
| **H1 · Flux** | The `ai-native-ref` source, verified with cosign, and the three umbrella names |
| **H2 · Host Kustomizations** | Stable names a child may depend on, such as `crds`, `security`, `security-openbao`, `observability` and `infrastructure` |
| **H3 · Substitution variables** | The cluster's variables: its name, environment, project ids, and the Vertex AI role and audience the model gateway uses |
| **H4 · Network** | The tailnet and public Gateways, Cilium's default deny with the settings gVisor needs, private DNS |
| **H5 · Namespaces, secrets and identity** | The platform's namespaces, OpenBao mounts, ZITADEL clients, PKI, and Pod Identity or Workload Identity |
| **H6 · Compute** | Karpenter on AWS (including an optional scale-to-zero bare-metal `substrate-microvm` NodePool exposing KVM `ate.dev/kvm` for hardware `microvm` isolation on `internal` workloads), a GKE Sandbox pool and GPU auto-provisioning on GCP, Kubernetes `1.37+` (for `PodCertificateRequest` projected volumes used by Agent Substrate's `servicedns` and `podidentity` signers) |
| **H7 · Data and storage** | CloudNativePG, Valkey, the model-weights filesystem on AWS, and an S3/object storage bucket for Agent Substrate snapshots |
| **H8 · Observability** | Scrapes, rules and dashboards accepted, the trace collector reachable, RunLore's webhook and knowledge base |

## Agent Substrate host requirements {#agent-substrate}

Running Maku on **Agent Substrate** (`runtimeMode: substrate`) adds three host-level requirements
on top of the base contract:

| Requirement | Contract |
|---|---|
| **Kubernetes `1.37+`** | Required for `PodCertificateRequest` projected volumes (`certificates.k8s.io`), used by Substrate's `servicedns` and `podidentity` signers to issue short-lived SPIFFE certificates for control-plane and egress-gateway mTLS |
| **Optional `substrate-microvm` NodePool** | A scale-to-zero bare-metal Karpenter NodePool exposing KVM (`ate.dev/kvm`) for hardware-virtualized Kata Containers + Cloud Hypervisor `microvm` isolation on `internal` workloads (`public` runs use gVisor) |
| **Snapshot object storage** | An S3/object storage bucket (S3 on AWS, GCS on GCP) for Agent Substrate filesystem snapshots and `sourceTag` workspace handoffs |

## What the platform guarantees back {#platform}

- Every workload keeps the host's
  [platform constitution](https://github.com/Smana/cloud-native-ref/blob/main/docs/platform-constitution.md):
  `xplane-*` names, a default-deny CiliumNetworkPolicy, requests and limits, both probes, a
  restricted security context and least-privilege RBAC.
- It writes to two host namespaces only: `observability` (scrapes, rules, dashboards and the agent
  trace collector) and `runlore` (one ConfigMap of values).
- Each release states the contract version it was tested against.

`task check` holds the platform to this: it clones the host at `HOST_REF`, swaps in this tree for the
host's AI paths, and runs the host's own manifest validation on the result.
