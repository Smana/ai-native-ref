# Model weights as signed images: design

**Date:** 2026-12-25 · **Status:** design approved in session, spec for review · **Overview:** [self-hosted serving](2026-12-25-self-hosted-serving-overview.md) · **Plan:** [plan](../plans/2026-12-25-model-weights-images-plan.md) · **Scope:** `Smana/ai-native-ref`: `models/`, `scripts/models/`, `.github/workflows/`, `security/base/`; `Smana/cloud-native-ref`: `opentofu/`, `security/base/kyverno/`

## Conclusion

CI is the only place that talks to Hugging Face. It downloads a model at a fixed revision, packages it as an ordinary container image, signs it, and pushes the same digest to ECR and Artifact Registry. The cluster mounts that image read-only and refuses an unsigned one.

```mermaid
flowchart LR
  F["models/&lt;name&gt;.yaml<br/>repo, revision, licence, file hashes"] --> B["build: one file, one layer"]
  B --> E["ECR"] --> S["cosign keyless signature"]
  E -- "copy, same digest" --> A["Artifact Registry"]
  S --> K["Kyverno: signature and identity"]
  A --> K
  K --> P["Pod: read-only image volume"]
```

## What replaces what

| Today | After |
|---|---|
| Preload Job, `pip install` at run time, internet egress | A CI workflow |
| S3 Files, EFS CSI driver, hand-copied volume handle | ECR |
| Cloud Storage FUSE bucket and per-pod identity | Artifact Registry |
| Hugging Face token in the cluster | None in the cluster; a CI secret only for gated models |
| No verification | Per-file hashes in Git, image signature, admission check |

## The catalogue file

One file per model in `models/<name>.yaml`:

```yaml
name: example
source:
  repository: org/model
  revision: <40-character commit>
  license: Apache-2.0
files:
  - path: config.json
    sha256: …
  - path: model-00001-of-00002.safetensors
    sha256: …
```

- The list is an allow-list. Only `safetensors`, JSON, tokenizer and chat-template files are accepted; `.py`, `.bin`, `.pt` and `.pkl` are refused, so no model code can reach the pod.
- A script fills in the hashes when a model is added; review sees them in the diff.
- A vendor's OpenSSF `model.sig` is not checked: that needs every file on disk at once and a trusted identity per vendor. The hashes in Git still fix the content.

## The image

- A plain OCI image, one uncompressed tar layer per file, files at the root. Weights do not compress, and Kubernetes image volumes accept images, not generic OCI artifacts.
- Labels record the source repository, revision, licence and a hash of the catalogue file. A commit id would change the digest of an unchanged catalogue. The licence file is included.
- Each file is streamed to compute its digest and, unless that layer blob is already in the registry, streamed again straight into the registry. Nothing is written to disk, because the default model's 16.4 GB file is larger than a standard CI runner's documented 14 GB.
- Reproducible: fixed timestamps and ownership, so the same catalogue file gives the same digest.
- The tag is `<name>:r<revision, 12 characters>-<catalogue hash, 8>`, since tags are immutable and a file list can change at the same revision. Claims use the digest.

## Registries and identities

- Registries outlive clusters, which are rebuilt often, so OpenTofu owns them in `cloud-native-ref`: an ECR repository prefix `xplane-models/` in `eu-west-3` and an Artifact Registry repository `xplane-models` in `europe-west4`.
- Tags are immutable. On ECR a lifecycle rule keeps the last 5 images per model. Artifact Registry cannot delete a tagged image while tags are immutable, so the owner prunes it by hand.
- CI authenticates with GitHub OIDC on both clouds (assuming a dedicated IAM role on AWS and impersonating a repository-scoped service account on GCP). Both trust only this repository's `model-weights.yaml` workflow on `main` and can push only to that prefix.
- Nodes pull with their existing node identity. Kyverno needs read access to the registry to check signatures: one `EPI` on AWS, one repository-level IAM binding in OpenTofu on GCP, because `GCPWorkloadIdentity` cannot grant access to a single registry.
- The host publishes the prefix as a Flux variable, `model_registry`, added to `HOST-CONTRACT.md`. Claims are then the same on both clouds.

## Admission

A Kyverno `ImageValidatingPolicy` on namespace `llm`:

- Every image volume must come from `${model_registry}`, by digest, with a keyless signature from this repository's `model-weights.yaml` workflow on `main` (checked in one short-circuiting expression so untrusted registries are never contacted).
- It denies, and it fails closed.

**Blocked on Kyverno 1.20.1.** The host runs 1.20.0, which cannot read image volumes: this policy then errors on every pod and, failing closed, would block all of `llm`. It merges only after the upgrade. The fix is in 1.20.1-rc.2 (2026-12-23). The policy ships with a test that a pod mounting an unsigned image volume is refused, so it cannot pass on 1.20.0. Until the host moves, the feature is documented as unverified at admission; the digest in the claim still fixes the content.

## The decision gate: cold pull time

No measurement exists for this node type. Public figures disagree with intuition: on a slow disk KServe measured 443 s for an image against 138 s from S3 for a 14 GB model. Our nodes use local NVMe, which should be much faster.

Measure with one 16.4 GB file, the default model's shape, on fresh `g6.xlarge` nodes, from pod scheduled to weights read, with and without parallel pull, three times each:

| Result | Decision |
|---|---|
| Image pull at most 60 s slower than streaming from S3 | Keep the image |
| Slower than that | Stream from a versioned, read-only bucket with vLLM's `runai_streamer`; the catalogue, hashes and CI build stay, and only the last step and the mount change |

This is the plan's first task, because it can change spec 1's API.

## Removing the old path

The manifests go through Git: the preload identities, the PVCs, the CSI pieces and `apps/aws-0/llm/s3-bucket.yaml`. The bucket already refuses deletion by Crossplane. **The owner deletes** the S3 bucket, the S3 Files filesystem, the `opentofu/aws/llm-platform` stack and the GCS bucket, by hand, after the demo passes on that cloud. The plan gives the commands and runs none of them.

## Success criteria

| # | Criterion |
|---|---|
| SC1 | The same catalogue file built twice gives the same digest |
| SC2 | A file whose hash differs, or a `.py` file, fails the build |
| SC3 | ECR and Artifact Registry serve the same digest |
| SC4 | A pod with an unsigned image volume is refused (needs Kyverno 1.20.1) |
| SC5 | No Hugging Face host, token or writable weights volume remains in the rendered bundle |

## Risks

| Risk | Handling |
|---|---|
| A layer near a registry limit | ECR accepts 200 GB; Artifact Registry documents no limit. The default model is one file of 16.4 GB, so its first real push is the check |
| One 16.4 GB layer cannot be pulled or unpacked in parallel with itself | The gate must use a file of that size, not several small ones |
| Licence forbids redistribution | The registries are private, and the catalogue requires a licence. Default models are Apache-2.0 or MIT |
| Parallel pull may not apply to image volumes | Measured in the gate above |
