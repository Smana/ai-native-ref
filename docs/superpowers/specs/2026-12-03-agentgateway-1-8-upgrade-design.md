# agentgateway 1.6.0 → 1.8.1, and the features worth adopting: design

**Date:** 2026-12-03 · **Status:** design, decided by the owner in a grilling session (Q16, Q19, Q20, 2026-12-03) · **Related:** Maku's [direct MCP connection](https://github.com/Smana/maku/pull/893) and "cluster tools for runs" designs (same session) · **Scope:** `infrastructure/base/agentgateway/`, `infrastructure/base/agent-gateway/`, `scripts/ci/gen-capabilities.py`, `scripts/ci/tests/`, `scripts/ops/k8s/`, `docs/runbooks/agent-factory/06-mcp.md`.

## Conclusion

agentgateway is pinned at v1.6.0. v1.8.1 (2026-12-01) changes no CRD field we use, closes an MCP authorization bypass we may be exposed to, and adds four features that fit the agents' gateway.

The work is two pull requests: the bump with only what it forces, then the adoption. Both merge on offline evidence; the live proof is batched into the next cluster session.

```mermaid
flowchart LR
  A["PR 1: bump to 1.8.1<br/>pins, forced fixes, bypass test"] --> B["PR 2: adopt<br/>requestModel, guardrails,<br/>conditional targets, rate limits"]
  B --> C["Next live session<br/>runbook 06, triager path"]
  M["Maku: cluster tools for runs"] -. "gives the federation real traffic" .-> B
```

## Owner decisions (2026-12-03)

| # | Decision |
|---|---|
| U1 | Two pull requests: bump first, adopt second. |
| U2 | Adopt four features: the model check on `llm.requestModel`, guardrails on tool output, conditional targets, MCP rate limits. |
| U3 | The metric and access-log additions (`outcome` label, `upstreamCalls`, active gauges) belong to the observability design, not here. |
| U4 | Offline evidence is enough to merge: `task check`, the wire tests against the real 1.8.1 proxy, and a new invalid-`id` test. Live proof comes in the next session. |
| U5 | The MCP federation stays, because Maku will give triager runs a second MCP server (owner Q17, Q24). |

## Facts (checked 2026-12-03)

- **CRDs:** the four CRDs only gain fields between the two tags.
- **Skip 1.8.0:** its CRD chart exceeds Flux's 1 MiB release Secret (upstream #4616); 1.8.1 fixes it (#4617).
- **Advisory GHSA-qm3r-hhvc-62cp** (fixed in 1.7.0): a request with an invalid `id` bypasses `mcpAuthorization`. It needs a server that accepts invalid ids; our four servers are untested.
- **Other advisories fixed on the way:** GHSA-jpww-24cc-55hq (unbounded metric labels; a run can mint tool-name series today), GHSA-gghm-86rw-mm23, GHSA-cmpv-28qp-fqjm, GHSA-865q-jmwq-g7g3, GHSA-8qfj-9cv9-8898 (not exposed by our configuration).
- **Upstream issues we work around:**

| Issue | State | Our workaround |
|---|---|---|
| #3834, session-key Secret overwritten | Fixed in 1.7.0 | Remove it from the reason for `sessionRouting: Stateless` |
| #3622, an upstream session drop kills its tools | Open | Keep `Stateless`; cite #3622 only |
| #3710, a denied tool looks like a typo | Fixed in 1.7.0: the proxy logs `mcp: authorization denied for tool: <name>` | The client answer stays opaque by design; the runbook reads the log |
| Body-parsed model check (`json(request.body).model`) | 1.7 exposes `llm.requestModel` | Deletable (PR 2) |
| #3523, #3739, #3184, #3835, #4242 | Open | Unchanged |

## PR 1: the bump

Only what the version change forces.

| Change | Files |
|---|---|
| Four pins to v1.8.1: two chart references, the controller tag and digest, the proxy tag and digest | `infrastructure/base/agentgateway/ocirepositories.yaml`, `helmrelease.yaml`, `infrastructure/base/agent-gateway/parameters.yaml` |
| A repeated header reads as a list in CEL since 1.7. Every `request.headers["x-ar-model"]` and `response.headers["x-ratelimit-remaining"]` expression is checked; a repeated `x-ar-model` must still be refused | `llm.yaml`, `anthropic.yaml`, `moonshot.yaml`, `mistral.yaml`, `policy-capabilities.yaml`, `policies-identity.yaml`, `scripts/ci/gen-capabilities.py` |
| A denied MCP call answers `-32602` `unknown resource` instead of `Unknown tool` | `docs/runbooks/agent-factory/06-mcp.md`, `scripts/ci/gen-capabilities.py` comment, `llm.yaml` comment |
| An oversized body answers 413 since 1.8; our "refused with 403" claim is re-tested and the text corrected | `policy-capabilities.yaml` header comment, `policy-frontend.yaml`, the gate text |
| `/v1/models` renders the model catalog since 1.7; the `directResponse` 404 must still win | `llm.yaml`, `anthropic.yaml`, a wire test |
| `Stateless` comment and test message cite #3622 only | `mcp.yaml`, `scripts/ci/tests/test-agent-mcp-scope.sh` |
| The chart still has no liveness probe: the post-renderer stays | `helmrelease.yaml` (no change, verified) |

**New test, required:** `scripts/ci/tests/test-agent-capabilities-wire.sh` gains a case that sends `tools/call` for a denied tool with an invalid `id` (a number as a string with a space, `null`, an object) through the real proxy and expects a refusal each time. It must fail on 1.6.0 if the backend accepts the id, and pass on 1.8.1.

**Not verified, to check in PR 1:** the `maku-gateway` chart renders the same header and body CEL patterns for the model gateway. If the repeated-header change affects it, the fix is a Maku pull request and a chart bump, not a patch here.

## PR 2: the adoption

| # | Feature | What changes | What it replaces |
|---|---|---|---|
| A1 | `llm.requestModel` in route authorization | `policy-capabilities.yaml` and its generator read the typed variable | The body-parsing expression, with its gzip-403 and 8Mi caveats |
| A2 | Guardrails on tool output | `spec.backend.mcp.guardrails.processors[]` on `agent-mcp`: a `tools/call` response processor that masks secret-shaped values in `mcp.result.content`, and a request processor that refuses Secret kinds with a tool error (`isError: true`, HTTP 200) | The HTTP-403 `capabilities-mcp-internal` rule on Secret kinds |
| A3 | Conditional targets | `spec.mcp.targets[].condition` on each target, generated from the profiles, so a target is contacted only when the caller's role may use it | Nothing; it narrows #3586 and #3708 |
| A4 | MCP rate limits | A per-run local limit on `tools/call` (`traffic.rateLimit.local[]`, key `jwt.sub`), answering a tool error when exceeded | Nothing; MCP calls are uncounted today |

- **Generated, not hand-written:** A2 to A4 are rendered by `scripts/ci/gen-capabilities.py` from the profiles, like the allow-lists. `test-agent-capabilities` fails on a hand edit.
- **Secret masking patterns:** neither this repository nor Maku holds a reusable regex list (Maku's redaction calls gitleaks as a library), so the plan defines seven patterns modelled on gitleaks rule ids (bearer tokens, private keys, cloud access keys, `password=`/`token=` pairs). They are reviewed against the gitleaks version Maku pins before merge.
- **Rate limit value:** 60 `tools/call` per minute per run, burst 20. 1.8.1 has no shadow mode for local rate limits, so it is enforced from the first deploy. The triager's real volume is unknown until it runs live; the value is revisited after the first live session.
- **MCP server versions:** `flux-operator-mcp` moves to a release that serves 2026-07-28 statelessly; the two VictoriaMetrics servers move to their current releases. The `mcp-go` ping switch (F29) is removed only if the wire test shows no server-to-client ping on the new versions.
- **Not adopted:** token exchange and cross-app access (they need `preserveToken`, which gate AG4 forbids), MCP Apps (`ui://` rewriting conflicts with `prefixMode: Always`), `AgentgatewayModel` (Maku's chart owns the model path), tasks and skills federation (no backend of ours serves them).

## Testing and proof (U4)

- `task check` on both pull requests.
- The wire tests run against the real proxy binary at the new version; the invalid-`id` case and one case per adopted feature are added.
- `scripts/ops/k8s/agent-probe-mcp.sh` and `agentgateway-poc-checks.py` keep speaking 2025-06-18 through the gateway's translation; one new probe call speaks 2026-07-28 (`server/discover`, no session, `Mcp-Method` and `Mcp-Name` headers).
- **Live checklist, written in PR 1, run in the next session:** runbook 06 is rewritten for the path that exists (a triager run through the gateway, once Maku's cluster tools ship; the probe until then), with the denial read from the proxy log.

## Not in this spec

- Dashboards, alerts and the new metric labels: the observability design.
- Giving runs a second MCP server: Maku's "cluster tools for runs" design.
- The model gateway's policies: Maku's `maku-gateway` chart.

## References

- [v1.7.0](https://github.com/agentgateway/agentgateway/releases/tag/v1.7.0), [v1.8.0](https://github.com/agentgateway/agentgateway/releases/tag/v1.8.0), [v1.8.1](https://github.com/agentgateway/agentgateway/releases/tag/v1.8.1) release notes
- [Release notes, latest](https://agentgateway.dev/docs/kubernetes/latest/reference/release-notes/)
- [MCP spec compatibility](https://agentgateway.dev/docs/kubernetes/latest/documentation/mcp/spec-compatibility/)
- [GHSA-qm3r-hhvc-62cp](https://github.com/agentgateway/agentgateway/security/advisories/GHSA-qm3r-hhvc-62cp)
