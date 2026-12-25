# Host contract

**Contract version 11**, tested against [cloud-native-ref](https://github.com/Smana/cloud-native-ref)
at the commit in [`HOST_REF`](HOST_REF).

What `cloud-native-ref` guarantees, and `ai-native-ref` may rely on. Copied from the AI platform
split design, §2 (ADR-0057), on 2026-10-23. Changing an item is a breaking change for both repositories: it lands
with a version bump of the pin and a note in both.

| Version | Changes |
|---|---|
| 11 | **Contract version 11** (ai-gateway on agentgateway and signed model weights, 2026-12-25). H1 Umbrellas adds `agentgateway-system` (shared umbrella readiness; `ai-gateway` and `agent-platform` depend on it, and `agent-platform` no longer depends on `ai-gateway`). H3 adds `model_registry` on both clouds. H4: `platform-tailscale-general` admits namespace `ai-gateway`. H5: namespace `ai-gateway` (`restricted`); OpenBao JWT role and policy `ai-gateway-keys` writing `platform/ai-gateway/clients/` only (while `openbao-platform` stays read-only and serves those keys to `apps` and `promptfoo`); Crossplane `agentgateway.dev` RBAC (`agentgatewaymodels`, `agentgatewaybackends` and their `/status`); Kyverno (`EPI/xplane-kyverno` on AWS) and GKE nodes (`roles/artifactregistry.reader` on GCP) read the `xplane-models` registry; AI boundary admits `agentgateway-system`, `ai-gateway`, and `llm-policies`. |
| 10 | **Contract version 10** (Gemini on Vertex AI from aws-0, 2026-11-26). H3 adds `gcp_project_id` and `gcp_vertex_wif_audience` (aws); H5 Workload identity: GCP trusts the AWS role of `EPI xplane-model-gateway` (`xplane-model-gateway-iam-role`) with the same prediction-only role, through Workload Identity Federation. |
| 9 | **Contract version 9** (Gemini on Vertex AI, 2026-11-26). H3 adds `gcp_vertex_predict_role`; H5 Workload identity names the prediction-only Vertex AI role a `GCPWorkloadIdentity` claim may request on gcp-0. |
| 8 | **Contract version 8** (the Slack App on aws-0, 2026-11-07). H4 Gateways: the `factory-slack` listener for `agent-system` is on both clouds' `platform-public`, no longer gcp-0's alone. |
| 6 | H8: RunLore's ingress admits the agent router, which reads its knowledge base at `/mcp` on 8080; RunLore is a session switch on aws-0 |
| 5 | H5 ZITADEL names the `runlore` machine user and its two keys; H8 names RunLore's factory paths (feature 14) |
| 4 | H4 gains the `factory-slack` listener of `platform-public` on gcp-0 (routes from `agent-system` only), for the Slack App's Events API (runbook 18) |
| 3 | H5 ZITADEL names the `factory-slack-app` machine user (client credentials, no project role) and where its client id, secret and project id are |
| 2 | H1 Source names both signing identities, the aws-0 un-suspend patch and the children's sources; H1 Feature branches is a pin edit on the branch, not a variable; H3 drops `ai_native_ref_tag` |

### H1 · Flux

| Item | Contract |
|---|---|
| Namespace | Every Flux `Kustomization` lives in `flux-system`; most sources and every HelmRelease live in their consumer's namespace (`agent-system`, `llm`, `envoy-*-system`, …); a few sources stay in `flux-system` |
| Shared sources | `HelmRepository/oauth2-proxy` (namespace `tooling`) |
| Source | `cloud-native-ref` defines one `OCIRepository` `ai-native-ref` in `flux-system` (`flux/sources/ocirepo-ai-native-ref.yaml`), `suspend: true` by default, pinned by digest with a tag for Renovate, verified with cosign against `ai-native-ref`'s release workflow (`release.yaml@refs/tags/v*`) and same-repository PR pre-releases (`ci.yaml@refs/pull/<N>/merge`). A cluster whose umbrellas are live un-suspends it with a `spec.patches` entry on its `flux-sources` Kustomization (aws-0, gcp-0) |
| Umbrellas | `agentgateway-system`, `ai-gateway`, `llm-platform`, `agent-platform`: `suspend: true` by default, `sourceRef` the `ai-native-ref` source, `path: ./clusters/<cluster>-<umbrella>`. `agentgateway-system` is the shared umbrella ready for Release B (the AI boundary permits it and `llm-policies`); `ai-gateway` and `agent-platform` depend on `agentgateway-system` (and `agent-platform` no longer depends on `ai-gateway`) |
| Children | Use `sourceRef: {kind: OCIRepository, name: ai-native-ref}`, never an `ExternalArtifact` of the `monorepo-split` ArtifactGenerator or `GitRepository/flux-system`. The AI Flux sources are applied by the artifact's own `ai-sources` child, not by the host's `flux-sources` |
| Default deploy | Does not fetch `ai-native-ref`: the source is suspended until the opt-in (§3), so an unreachable artifact can never block a default deploy |
| Feature branches | `ai-native-ref` CI pushes a signed pre-release artifact per same-repository PR; a cnref feature branch pins it (tag and digest) in the source file, and the cluster tracks that branch with `TF_VAR_flux_git_ref`. Flux pulls the digest when both are set, so a tag variable alone would change nothing |

### H2 · Host Kustomizations children may depend on

Stable names in `flux-system`. Renaming one breaks a child's `dependsOn`.

| Name | Provides |
|---|---|
| `crds` | Gateway API (with the Inference Extension), Cilium, External Secrets, VictoriaMetrics operator, grafana-operator, Kyverno, cert-manager, Karpenter CRDs |
| `crossplane-configuration` | The XRDs and compositions in `cloud.ogenki.io` |
| `security` | Kyverno, External Secrets, cert-manager, the platform PKI issuers |
| `security-openbao` | OpenBao reachable, its CA published |
| `eks-pod-identities` (aws) | The `EPI` composition's prerequisites |
| `karpenter-nodepools` (aws) | Karpenter and the shared `EC2NodeClass`es |
| `observability` | VictoriaMetrics, VictoriaLogs, VictoriaTraces, Grafana with its datasources |
| `apps` | The host apps layer, for children that must come after it |
| `infrastructure` | KEDA, the Atlas operator and the cluster add-ons `llm-platform-apps` waits for |

### H3 · Substitution variables

Children use `postBuild.substituteFrom` the ConfigMap `<eks|gke>-<cluster>-vars` in `flux-system`
(today `eks-aws-0-vars` and `gke-gcp-0-vars`). Keys the AI platform reads:

| Key | Used for |
|---|---|
| `cluster_name` | OpenBao JWT auth paths (`jwt/${cluster_name}`), Karpenter's node role |
| `environment` | Karpenter subnet and security-group discovery |
| `project_id` (gcp) | The model bucket and its volume, maku-broker backups, the Vertex AI project the model gateway calls |
| `gcp_vertex_predict_role` (gcp) | The prediction-only Vertex AI role, for the model gateway's `GCPWorkloadIdentity` claim |
| `gcp_project_id`, `gcp_vertex_wif_audience` (aws) | The Vertex AI project the model gateway calls on aws-0, and the `audience` of its `external_account` credential |
| `private_domain_name`, `public_domain_name` | Hostnames on the tailnet and public Gateways |
| `identity_provider_url` | ZITADEL issuer for humans (rooms, run API) |
| `oidc_issuer_url`, `oidc_issuer_host`, `oidc_jwks_uri`, `oidc_jwks_host` | The cluster's ServiceAccount issuer, for run tokens at the gateway and the broker |
| `region` | Cloud region in backends and buckets |
| `storage_class` | Persistent volumes |
| `llm_hf_token_secret` | The model-download secret name |
| `model_registry` | Registry prefix of signed model weights images, for claims and the `llm` admission policy |

Grafana dashboard variables (`${datasource}`, `${model}`) are not Flux substitutions.

### H4 · Network

| Item | Contract |
|---|---|
| Gateways | `platform-tailscale-general` (tailnet, admitting namespace `ai-gateway`) and `platform-public` (internet, with a `policy-bot` listener for `merge-gate` and a `factory-slack` listener for `agent-system`, both on both clouds), Gateway API, in the namespaces their routes reference today |
| Cilium | Default-deny CNP is the constitution's rule; `socketLB.hostNamespaceOnly: true` on both clouds (gVisor needs it) and the startup taint on every node pool (F2) |
| DNS | Hostnames under `private_domain_name` resolve on the tailnet |

### H5 · Namespaces, secrets and identity

| Item | Contract |
|---|---|
| Namespaces | The host creates `agents`, `agent-system`, `agent-gateway`, `ai-gateway` (`restricted`), `llm`, `llm-gateway`, `envoy-ai-gateway-system`, `envoy-gateway-system` and `merge-gate`, with their PSA labels (`agents` is `restricted`) |
| OpenBao | Mounts `agents` and `merge-gate` (both clouds), with the policies in `opentofu/<cloud>/openbao/management` and the JWT auth roles at `jwt/${cluster_name}` from `opentofu/<cloud>/{eks,gke}/configure/openbao.tf` that the `agents-secrets` and `merge-gate-secrets` stores log in with; plus the `ai-gateway-keys` policy and JWT role (ServiceAccount `ai-gateway/ai-gateway-keys`), the only writer role, scoped to `platform/data/ai-gateway/clients/*` and `platform/metadata/ai-gateway/clients/*` (`external-secrets` stays read-only and serves those keys to `apps` and `promptfoo`) |
| Stores | `ai-native-ref` creates its own namespaced stores (`agents-secrets`, `merge-gate-secrets`); it reads the cluster-wide `openbao-platform` store only where it does today, and the CA from `openbao-ca` |
| ZITADEL | The rooms and `maku` OIDC clients, the `factory-slack-app` machine user (client credentials, no project role; its client id, secret and project id at `agents/factory-slack-principal`), the `runlore` machine user (client credentials, no project role; its full key at `platform/runlore/factory-principal`, its client id and project id at `agents/runlore-principal`), and the link-only GitHub IdP, provisioned by the host's scripts |
| PKI | The OpenBao PKI role signs certificates for the broker's in-cluster and private names (F7) |
| Workload identity | EKS Pod Identity (never IRSA) and GKE Workload Identity, through the `EPI` and `GCPWorkloadIdentity` compositions. On gcp-0 a claim may request `${gcp_vertex_predict_role}` (`aiplatform.endpoints.predict` only, `opentofu/gcp/gke/init/iam.tf`), the model gateway's Gemini calls. On aws-0 GCP trusts one role, `xplane-model-gateway-iam-role` (the role `EPI xplane-model-gateway` creates for `agent-gateway/model-gateway`), with that same role and nothing else (`opentofu/shared/aws-gcp-federation/vertex.tf`): renaming the claim breaks the trust. For signed model weights (`xplane-models`), `EPI/xplane-kyverno` grants `kyverno-admission-controller` ECR read access on aws-0 (`security/base/epis/kyverno.yaml`), and `opentofu/gcp/gke/init/registry.tf` grants `roles/artifactregistry.reader` to both GKE nodes and `kyverno-admission-controller` on gcp-0 |
| Crossplane RBAC | `inference-service:aggregate-to-crossplane` (`infrastructure/base/crossplane/rbac/aggregate-rbac.yaml`) grants `*` on `agentgateway.dev` resources `agentgatewaymodels`, `agentgatewaymodels/status`, `agentgatewaybackends`, and `agentgatewaybackends/status` |

### H6 · Compute

| Item | Contract |
|---|---|
| AWS | Karpenter, its node role `Karpenter-${cluster_name}`, subnets and security groups discoverable by `${environment}`, GPU-capable instance families allowed in the account. The gVisor and GPU `EC2NodeClass`es are `ai-native-ref`'s |
| GCP | A GKE Sandbox node pool (`opentofu/gcp/gke/init/sandbox.tf`) and node auto-provisioning for GPUs |
| Kubernetes | The versions in `opentofu/config.tm.hcl`; GKE ≥ 1.35.0-gke.1171000 for the 120 s Spot window |

### H7 · Data and storage

CNPG through `SQLInstance`, Valkey through `KVStore`, and on AWS the S3 Files filesystem for model
weights from `opentofu/aws/llm-platform`, mounted through the EFS CSI driver.

### H8 · Observability

VictoriaMetrics accepts `VMServiceScrape` and `VMRule`, grafana-operator accepts `GrafanaDashboard`
in folders the AI platform names, the trace collector's OTLP endpoint is reachable, and the
datasource names in H2's `observability` are stable. The host's RunLore HelmRelease reads the
ConfigMap `runlore-factory-values` in `runlore` through `valuesFrom` with `optional: true`, so it
deploys without the AI platform. RunLore's Service `runlore` in `runlore` serves the
room broker's webhooks on 8080 at `/factory/webhook`; RunLore's egress reaches the factory
(`agent-system`, `agent-factory`, 8082) and Alertmanager (`observability`, 9093), and its ingress
admits `agent-system`'s `room-broker` and `agent-gateway`'s `agent-router`, which reads the knowledge base at `/mcp` on 8080. The rule is L4: any caller the port admits reaches `/mcp`, which is read-only and serves public text. RunLore itself is a session switch on aws-0.

### What `ai-native-ref` guarantees back

- Every workload keeps the constitution: `xplane-*` names for composed resources, default-deny CNP,
  requests and limits, both probes, restricted security context, least-privilege RBAC.
- It writes to two host namespaces only: `observability` (scrapes, rules, dashboards, the agent
  trace collector) and `runlore` (the `runlore-factory-values` ConfigMap, H8).
- Each release states the host contract version it was tested against.
