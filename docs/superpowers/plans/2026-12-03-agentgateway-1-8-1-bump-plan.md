# agentgateway 1.6.0 → 1.8.1 Bump: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move the agents' gateway from agentgateway v1.6.0 to v1.8.1 with only what the version forces, and prove offline that the MCP authorization bypass GHSA-qm3r-hhvc-62cp is closed.

**Architecture:** Four pins move together (two charts, the controller image, the proxy image). The wire suites run the real proxy image that `infrastructure/base/agent-gateway/parameters.yaml` pins, standalone in Docker, so bumping that pin is what moves the binary under test. Every behaviour change between the two tags gets one wire case written first, seen on 1.6.0, then seen on 1.8.1.

**Tech Stack:** Flux `OCIRepository`/`HelmRelease`, agentgateway CRDs (`agentgateway.dev/v1alpha1`), Bash and Python suites under `scripts/ci/tests/`, Docker, `crane` or `skopeo`.

**Spec:** [`docs/superpowers/specs/2026-12-03-agentgateway-1-8-upgrade-design.md`](../specs/2026-12-03-agentgateway-1-8-upgrade-design.md), section "PR 1: the bump". Decisions U1 to U5 are fixed.

## Execution measurements

- **Task 1, v1.6.0 (2026-12-03):** all four cases passed; the control and string id returned HTTP 400, while null and object ids returned HTTP 202. The fake server saw no call in any case, so the advisory did not reproduce with this request shape. The suite printed `PASS`.
- **Task 2, v1.8.1 digests (2026-12-03):** `regctl image digest` resolved `charts/agentgateway-crds` to `sha256:52711651d4afe72d690bc2c500094054a0a63f665ccc85b50b76062487d4d408`, `charts/agentgateway` to `sha256:cd6f775d60e421c877823c51b4b07bfedefae35d5c62eee0a40431794ba4f03a`, `controller` to `sha256:3020537a8a54041b7fdfe011e1510d24956056ca82788beb72e9e2643f465813`, and `agentgateway` to `sha256:d6298255637ec9712b02287d7eb097dc419dd2093b0946567714b51838b9b695`. `docker buildx imagetools inspect` returned the same two image index digests.
- **Task 2, chart shape (2026-12-03):** the controller chart rendered zero `livenessProbe` occurrences and one `containerPort: 9093`, so the post-renderer stays unchanged. The CRD chart rendered four CRDs. Its CRDs are minified JSON, so the plan's `grep '^kind:'` returned zero; counting `"kind":"CustomResourceDefinition"` returned four.
- **Task 2, v1.8.1 wire suites (2026-12-03):** capabilities, cache and providers each exited 0 and printed `PASS`. All four invalid-id cases passed (HTTP 400, no upstream call); null and object ids changed from v1.6.0's HTTP 202 to HTTP 400. Cache token counts were unchanged. The gate unit suite printed `all passed` inside `.composite`; running it directly outside the composite cannot import the host-provided `yamlcompat` module.
- **Task 3, repeated `x-ar-model` (2026-12-03):** all three repeated-header requests returned 403 on v1.8.1 and none reached the upstream, including two allowed aliases and a repeated identical alias. The existing fail-closed expressions therefore need no rewrite.
- **Task 3, budget 429 rewrite (2026-12-03):** a bare upstream 429 with one `x-ratelimit-remaining: 0` was rewritten to name `agent_budget_exhausted`; with the header repeated it remained an untouched bare 429. Both cases passed, so the listener expression needs no manifest change and no 5xx concatenation error occurred.
- **Task 4, denial (2026-12-03):** the control returned `{"jsonrpc":"2.0","id":7,"error":{"code":-32602,"message":"unknown resource"}}`; both new assertions passed. The proxy logged `error="mcp: authorization denied for tool: flux-operator-mcp_get_kubernetes_resources" reason=Authorization` with HTTP 400.
- **Task 4, unknown model (2026-12-03):** exercising the committed backend request transformation without the route authorization returned `failed to process LLM request: missing field: model not specified`. The plan's suggested `budget` route could not measure this because it intentionally has no request transformation; a temporary test-only route used the real backend transformation and was removed after measurement. The full wire suite still printed `PASS`.
- **Task 5, oversized body (2026-12-03):** the initial 3 MiB request returned HTTP 200 and reached the fake upstream. Investigation found that the wire harness omitted the committed frontend buffer: v1.8.1 `schema/config.md` documents a 2 MiB general default but 32 MiB once a request enters LLM processing, and `crates/agentgateway/src/proxy/httpproxy.rs` installs that 32 MiB limit before CEL buffering. Thus 3 MiB was below the applicable standalone default, not an authorization bypass. The harness now maps `policy-frontend.yaml`'s 8 MiB `frontendPolicies.http.maxBufferSize`. With that production boundary, a 9 MiB body returned **403**, not 413, and never reached the upstream; the test and comments retain the measured 403 behavior.
- **Task 6, `/v1/models` (2026-12-03):** with a token the route returned the direct response's 404 body (`model listing is not served on agent-router`), not the built-in catalog and with no `claude-` model list; without a token it returned 401. All assertions passed.
- **Task 8, re-measurements (2026-12-03):** cache conversion and token counts were unchanged on v1.8.1, as were the providers' wire cases. The v1.8.1 `crates/agentgateway/src/telemetry/log.rs` source still emits `gen_ai.usage.input_tokens`, `gen_ai.usage.cache_read.input_tokens`, `gen_ai.usage.cache_creation.input_tokens`, `gen_ai.usage.output_tokens`, and `gen_ai.request.model`, so only the stale 1.6 qualifier was removed. No agent-gateway route sets a retry policy.
- **Task 9, 2026-07-28 discovery (2026-12-03):** the plan's empty params returned 400, requiring `_meta.protocolVersion`; upstream tests and source showed the actual namespaced keys `io.modelcontextprotocol/protocolVersion`, `io.modelcontextprotocol/clientInfo`, and `io.modelcontextprotocol/clientCapabilities`. With those fields, discovery returned HTTP 200. The fake initially returned an incompatible empty result and an SSE error, so it now returns a real discovery result; both wire assertions pass. The ops probe emits the same metadata without an initialize or session.
- **Task 10, Maku render (2026-12-03):** the complete header/body-read list is `response.headers["x-ratelimit-limit"]` and `response.headers["x-ratelimit-reset"]` at lines 775-776, 838-839, and 901-902, concatenated into the budget 429 message. There are no request-header, request-body, `llmRequest`, or `requestModel` reads. Task 3's single-header case covers the gateway's own 429; no Maku CEL change is required. The render's `AgentgatewayParameters` at lines 622-626 still pins `cr.agentgateway.dev/agentgateway:v1.6.0@sha256:9d3e6044ddcdc0878b1787f77bd401252b95e22684203fb5e874c4c42d2ed90c`; moving that model-gateway data plane is a Maku chart/value change and is deliberately not patched here.
- **Task 12, offline evidence (2026-12-03):** after rebase onto `origin/main`, `task check` exited 0 in 199 seconds. Its runner reported `78 passed, 0 skipped, 0 failed`; `test-agent-capabilities-wire`, `test-agent-gateway-cache-wire`, and `test-agent-gateway-providers-wire` each printed `PASS`. Link validation, the Hugo site build, doc-path checks, and source checks passed. `pre-commit run --from-ref origin/main --to-ref HEAD` passed every applicable hook (JSON and symlink hooks had no files to check). No PR, push, merge, tag, release, or cluster operation was performed.

## Global Constraints

- **Worktree:** work in a git worktree branched from a freshly fetched `origin/main`; run `mise trust` in it first; rebase onto `origin/main` before every push. Never run a command with `HOME` overridden.
- **Scope (U1):** this PR is the bump only. No `llm.requestModel`, guardrail, conditional target or rate limit: those are the adoption plan (`2026-12-03-agentgateway-feature-adoption-plan.md`).
- **Version:** v1.8.1 exactly. Never v1.8.0: its CRD chart exceeds Flux's 1 MiB release Secret (upstream #4616).
- **Evidence (U4):** `task check` exits 0, and the three wire suites print `PASS` with a Docker daemon running. A suite that prints `SKIP` (exit 77) is not evidence.
- **Generated files:** `infrastructure/base/agent-gateway/policy-capabilities.yaml` and the `matchExpressions` lists in `mcp.yaml` are written only by `python3 scripts/ci/gen-capabilities.py --write`.
- **Maku's chart:** a fix needed in `maku-gateway`'s rendered CEL is a Maku pull request and a chart bump, never a patch here.
- **Commits:** conventional, in English, no trailers, one concern per commit.
- **No cluster:** nothing in this plan touches a cluster. The live checklist is written here and run in the next live session.

## How to run one suite

```bash
docker info >/dev/null && bash scripts/ci/tests/test-agent-capabilities-wire.sh
```

Each suite prints one `ok` or `FAIL` line per case and `PASS` at the end. `python3 -c 'import yaml'` must succeed (use the system Python if the mise one has no PyYAML).

## File map

| File | Change |
|---|---|
| `infrastructure/base/agentgateway/ocirepositories.yaml:13-14,25-26` | two chart tags and digests |
| `infrastructure/base/agentgateway/helmrelease.yaml:25-26` | controller tag and digest, comment |
| `infrastructure/base/agent-gateway/parameters.yaml:16-17,33` | proxy tag and digest, comment |
| `scripts/ci/tests/test-agent-capabilities-wire.sh` | new cases: invalid `id`, repeated header, denial code, oversized body, `/v1/models` body, budget 429, 2026-07-28 |
| `scripts/ci/gen-capabilities.py:17-18,31-33,72-75,85-95` | comments and `HEADER` text |
| `infrastructure/base/agent-gateway/{llm,anthropic,mcp,policy-frontend,policies-identity,mistral}.yaml` | comments only |
| `scripts/ci/flux-schema/assert-agent-gateway.py`, `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:441` | gate text, one fixture tag |
| `scripts/ci/tests/test-agent-mcp-scope.sh:117` | message cites #3622 only |
| `scripts/ops/k8s/agent-probe-mcp.sh` | one 2026-07-28 call |
| `docs/runbooks/agent-factory/06-mcp.md` | denial text, live checklist |

---

### Task 1: the invalid-`id` case, written first and seen on 1.6.0

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (insert before line 318, `[ "$fails" -eq 0 ] || …`)

**Interfaces:**
- Consumes: the script's `rpc <aud> <message>` helper (lines 259-266), which empties `$tmp/mcp.jsonl`, posts to `/mcp`, saves the reply in `$tmp/rpc.out` and prints `<status> <arguments the server saw, or ->`. The fake server (`fake_mcp.py`, lines 94-128) echoes any `id` it is given and records every `tools/call`, so it "accepts invalid ids".
- Produces: the helper `denied_id <what> <id as raw JSON>`, reused by nothing else.

- [ ] **Step 1: add the cases**

Insert before `[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }`:

```bash
# GHSA-qm3r-hhvc-62cp (fixed in 1.7.0): a tools/call with an invalid id skipped mcpAuthorization. The
# implementer's Allow list does not grant get_kubernetes_resources; the fake server echoes any id, so
# only the gateway stands between the call and the server.
I=agent-router.implementer.internal
denied_id() {  # denied_id <what> <id as raw JSON>
  local got
  got="$(rpc $I "{\"jsonrpc\": \"2.0\", \"id\": $2, \"method\": \"tools/call\", \"params\": {\"name\": \"flux-operator-mcp_get_kubernetes_resources\", \"arguments\": {\"apiVersion\": \"v1\", \"kind\": \"Pod\"}}}")"
  if [ "${got#* }" != "-" ]; then fail "$1: the server saw the call: $got"; return; fi
  grep -q '"isError":false' "$tmp/rpc.out" && { fail "$1: the client got a tool result: $(head -c 200 "$tmp/rpc.out")"; return; }
  echo "ok    $1 (${got%% *}, the server saw no call)"
}
echo "an invalid id does not skip the Allow list (GHSA-qm3r-hhvc-62cp)"
denied_id "a denied tool with a valid id is refused (control)" 7
denied_id "a denied tool with id \"7 \" (a number as a string with a space) is refused" '"7 "'
denied_id "a denied tool with id null is refused" null
denied_id "a denied tool with an object id is refused" '{"n": 7}'
```

- [ ] **Step 2: run it on the committed pin (v1.6.0) and record the result**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | tail -12`

Expected on 1.6.0: the control line is `ok`; at least one of the three invalid-`id` lines is `FAIL … the server saw the call` (the advisory applies, since the fake accepts the id). Paste the four lines into the PR description under "Before (v1.6.0)". If all four are `ok` on 1.6.0, say so in the PR description: the advisory then did not apply to this shape, and the case still guards 1.8.1.

- [ ] **Step 3: commit**

```bash
git add scripts/ci/tests/test-agent-capabilities-wire.sh
git commit -m "test(agent-gateway): refuse a denied MCP tool call that carries an invalid id"
```

`task check` is red between this commit and Task 2 if Step 2 failed; that is the intended order. Do not push between them.

---

### Task 2: the four pins

**Files:**
- Modify: `infrastructure/base/agentgateway/ocirepositories.yaml:13-14` and `:25-26`
- Modify: `infrastructure/base/agentgateway/helmrelease.yaml:25-26`
- Modify: `infrastructure/base/agent-gateway/parameters.yaml:16-17`
- Modify: `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:441`

**Interfaces:**
- Produces: the proxy image `cr.agentgateway.dev/agentgateway:v1.8.1@<digest>`. The three wire suites (`test-agent-capabilities-wire.sh:142-143,199`, `test-agent-gateway-cache-wire.sh:115,161`, `test-agent-gateway-providers-wire.sh:85,144`) read `registry`, `repository`, `tag` and `digest` from `parameters.yaml` and run that image: this edit is the bump of the binary under test. No suite names the version elsewhere.

- [ ] **Step 1: resolve the four digests**

```bash
for ref in charts/agentgateway-crds charts/agentgateway controller agentgateway; do
  printf '%s ' "$ref"; crane digest "cr.agentgateway.dev/$ref:v1.8.1"
done
```

Without `crane`: `skopeo inspect --format '{{.Digest}}' "docker://cr.agentgateway.dev/$ref:v1.8.1"` (the form `docs/superpowers/plans/2026-10-04-agent-run-disruption-plan.md:465` uses). Expected: four `sha256:` lines of 64 hex characters. Cross-check the two image digests with a second tool or `docker buildx imagetools inspect cr.agentgateway.dev/agentgateway:v1.8.1`: a multi-arch image must be pinned by its index digest, which `crane digest` prints.

- [ ] **Step 2: write the pins**

`ocirepositories.yaml`, both documents:

```yaml
  ref:
    tag: "v1.8.1"
    digest: sha256:<charts/agentgateway-crds digest for the first, charts/agentgateway for the second>
```

`helmrelease.yaml:25-26`:

```yaml
        tag: "v1.8.1@sha256:<controller digest>"
    # Since 1.6: drops the Istio permissions from the controller's ClusterRole.
```

`parameters.yaml:16-17`:

```yaml
    tag: v1.8.1
    digest: sha256:<agentgateway digest>
```

`test-assert-agent-gateway.py:441`, the fixture only (the assertion is "a tag-only image fails"):

```python
expect("a tag-only image fails", lambda o: params(o).update({"image": {"tag": "v1.8.1"}}), "AG9")
```

- [ ] **Step 3: the chart still has no liveness probe (the post-renderer stays)**

```bash
helm template agentgateway oci://cr.agentgateway.dev/charts/agentgateway --version v1.8.1 \
  --namespace agentgateway-system | grep -c livenessProbe
```

Expected: `0`. Then `helmrelease.yaml:55-70` (the `postRenderers` patch adding `livenessProbe` on `/readyz:9093`) is unchanged. If the count is not 0, stop: the patch's `op: add` would replace the chart's probe, and the spec's "no change, verified" row no longer holds; report it instead of editing.

Also confirm the port the patch names still exists: the same render must contain `containerPort: 9093`.

- [ ] **Step 4: the CRDs only gain fields**

```bash
helm template c oci://cr.agentgateway.dev/charts/agentgateway-crds --version v1.8.1 | grep -c '^kind: CustomResourceDefinition'
```

Expected: `4` or more, and `task validate` (inside `task check`, Task 12) accepts every committed `AgentgatewayBackend`, `AgentgatewayPolicy` and `AgentgatewayParameters`. `infrastructure/base/agentgateway/helmrelease-crds.yaml` needs no edit.

- [ ] **Step 5: run the wire suites on 1.8.1**

```bash
for s in test-agent-capabilities-wire test-agent-gateway-cache-wire test-agent-gateway-providers-wire; do
  bash scripts/ci/tests/$s.sh > /tmp/claude-$s.log 2>&1; echo "$s exit=$? $(tail -1 /tmp/claude-$s.log)"
done
python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | tail -3
```

Expected: the four invalid-`id` lines of Task 1 are `ok`. Other cases may now fail: each is a behaviour change the next tasks own (Task 3 repeated headers, Task 4 denial code, Task 5 body size, Task 6 `/v1/models`). A failure none of those tasks names is a finding: read the gateway's log (`docker logs` is printed by the suite on a start failure), fix the standalone config mapping in the suite if a config key was renamed (the v1.8.1 schema is `gh api -H 'Accept: application/vnd.github.raw' 'repos/agentgateway/agentgateway/contents/schema/config.md?ref=v1.8.1'`), and note it in the PR description.

`test-agent-gateway-cache-wire.sh` and `test-agent-cost-rules.sh:83` hold token counts "measured on agentgateway 1.6": if the cache suite's numbers moved, the gateway's accounting changed and this is not a forced fix. Stop and report.

- [ ] **Step 6: commit**

```bash
git add infrastructure/base/agentgateway infrastructure/base/agent-gateway/parameters.yaml scripts/ci/tests/flux-schema/test-assert-agent-gateway.py
git commit -m "feat(agentgateway): pin the charts, the controller and the proxy to v1.8.1"
```

---

### Task 3: a repeated header reads as a list

Since 1.7 `request.headers["x"]` returns a list when the header appears more than once. The expressions that read a header:

| File:line | Expression | Owner |
|---|---|---|
| `infrastructure/base/agent-gateway/llm.yaml:74`, `:112` | `("x-ar-model" in request.headers ? request.headers["x-ar-model"] : llmRequest.model).with(m, m in [...] ? m : null)` | hand-written, pinned by AG12 |
| `infrastructure/base/agent-gateway/anthropic.yaml:40` | same | hand-written |
| `infrastructure/base/agent-gateway/moonshot.yaml:41` | same, `["kimi-frontier"]` | hand-written |
| `infrastructure/base/agent-gateway/mistral.yaml:38` | same, `["mistral-light", "mistral-standard"]` | hand-written |
| `infrastructure/base/agent-gateway/policy-capabilities.yaml:48`, `:71` | `(… : json(request.body).model).with(m, (aud && m in [...]) || …)` | `scripts/ci/gen-capabilities.py:76` (`EFFECTIVE_MODEL`) |
| `scripts/ci/flux-schema/assert-agent-gateway.py:194`, `:201` | the gate's copies of both forms | gate AG12, AG14 |
| `scripts/ci/tests/test-gen-capabilities.py:184` | golden of the model rule | test |
| `infrastructure/base/agent-gateway/policies-identity.yaml:81,84,85` and `:140,143,144` | `default(response.headers["x-ratelimit-remaining"], "") == "0"`, and `-limit`, `-reset` concatenated into the message | hand-written |

A list is a member of no alias list, so `m in [...]` is false for it: the route rule refuses and the transformation answers `null`. The expected outcome is **no rewrite**; the cases below prove it.

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (after line 250, the empty `x-ar-model` case; the fake upstream at lines 72-92; the route loop at lines 157-167)

- [ ] **Step 1: add the repeated-`x-ar-model` cases**

After line 250:

```bash
# Since 1.7 a repeated header reads as a list in CEL. A list is in no profile's model list: refused,
# whatever the values and their order, and the upstream sees nothing.
: > "$tmp/upstream.jsonl"
expect "x-ar-model sent twice with two allowed aliases is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-standard')"
expect "x-ar-model sent twice, an allowed alias then a refused one, is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-frontier')"
expect "x-ar-model sent twice, the same allowed alias, is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-light')"
[ -s "$tmp/upstream.jsonl" ] && fail "a repeated x-ar-model reached the upstream: $(cat "$tmp/upstream.jsonl")" \
  || echo "ok    no repeated-header call reached the upstream"
```

- [ ] **Step 2: run**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'x-ar-model sent twice|repeated-header'`

Expected on 1.8.1: four `ok` lines. Then no manifest changes, and Step 5 only adds the comment.

- [ ] **Step 3 (only if a line of Step 2 is `FAIL`): the rewritten form**

The rule must refuse a value that is not one string. Change `scripts/ci/gen-capabilities.py:118`:

```python
    return f"{EFFECTIVE_MODEL}.with(m, string(m) == m && ({alternatives}))"
```

and the gate's parser to match (`scripts/ci/flux-schema/assert-agent-gateway.py:996-998`, `head, tail = f"{EFFECTIVE_MODEL}.with(m, ", ")"` becomes `head, tail = f"{EFFECTIVE_MODEL}.with(m, string(m) == m && (", "))"`), the golden at `scripts/ci/tests/test-gen-capabilities.py:184-186`, then `python3 scripts/ci/gen-capabilities.py --write`. The backends' transformation gets the same guard in `assert-agent-gateway.py:194-195` (`model_allowlist`) and the five hand-written lines in the table: `.with(m, string(m) == m && m in [...] ? m : null)`. Re-run Step 2 and `python3 scripts/ci/tests/test-gen-capabilities.py && python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py`: all green. If `string(m) == m` itself errors on a list, that error refuses the call, which is the wanted result; the Step 2 lines say which happened.

- [ ] **Step 4: the budget 429 rewrite, single and repeated `x-ratelimit-remaining`**

The listener's response transformation (`policies-identity.yaml:79-86`, `:138-145`) is not in the wire config today. Add it and a fake upstream that answers a bare 429.

In `fake.py` (line 77, start of `do_POST`), before the body is used for the reply:

```python
        if body.get("model", "").startswith("budget-"):
            # A bare 429 as the budget's: no content-type; x-ratelimit-remaining once or twice.
            self.send_response(429)
            for _ in range(2 if body["model"] == "budget-twice" else 1):
                self.send_header("x-ratelimit-remaining", "0")
            self.send_header("x-ratelimit-limit", "100")
            self.send_header("x-ratelimit-reset", "30")
            self.send_header("content-length", "0")
            self.end_headers()
            return
```

Move the existing `body = json.loads(...)` line above it if needed so `body` is defined first.

In the config renderer, after line 167 (`routes.append({...})` inside the `for rule` loop), add a route the model rule does not guard, so the fake's model name reaches the upstream untouched:

```python
transform = listener["spec"]["traffic"]["transformation"]["response"]["body"]
routes.append({"name": "budget", "matches": [{"path": {"pathPrefix": "/budget"}}],
               "policies": {"backendAuth": {"key": "test-key"}, "transformations": {"response": {"body": transform}},
                            "urlRewrite": {"path": {"prefix": "/v1"}}},
               "backends": [{"ai": {"name": "anthropic-raw", "provider": {"anthropic": {}},
                                    "hostOverride": f"127.0.0.1:{upstream}"}}]})
```

Check the two policy keys against the v1.8.1 standalone schema before running (`policies.transformations.response.body` is at `schema/config.md` line 644 of that tag; find the rewrite key with `grep -n 'urlRewrite' config.md`). If the provider refuses an unknown model before the upstream, give the route `"policies": {"ai": {"routes": {"/v1/messages": "passthrough"}}}` on the backend instead.

Cases, after the `/v1/models` case (line 253):

```bash
budget() {  # budget <model>: "<status> <1 if the body names agent_budget_exhausted, else 0>"
  local code
  code="$(curl -s -o "$tmp/budget.out" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/budget/messages" \
    -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' \
    -d "{\"model\": \"$1\", \"max_tokens\": 8, \"messages\": [{\"role\": \"user\", \"content\": \"hi\"}]}")"
  echo "$code $(grep -c agent_budget_exhausted "$tmp/budget.out")"
}
expect "a bare 429 with x-ratelimit-remaining: 0 once names the budget" "429 1" "$(budget budget-once)"
expect "the same 429 with the header twice passes through untouched, still a 429" "429 0" "$(budget budget-twice)"
```

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E '429'`. Expected: two `ok` lines. The second is the fail-safe: a list is not `"0"`, the expression answers `null`, the 429 passes bare. The gateway's own budget answer never repeats the header, so the manifests do not change. If the first line fails with a 5xx, the `+ default(response.headers["x-ratelimit-limit"], …)` concatenation met a list: report it; do not rewrite the expression in this PR without the owner (the same expression is rendered by Maku's chart, Task 10).

- [ ] **Step 5: say it where the expression lives**

`scripts/ci/gen-capabilities.py`, replace lines 72-75:

```python
# The model a call reaches: the identity proxy's pin when present (P4), else the body's. The rule parses
# the body itself (llm.requestModel replaces that in the adoption PR). Since agentgateway 1.7 a header
# sent twice reads as a list, which is in no model list: refused (wire test). AG12 pins the backends'
# `model` transformation to the same header.
```

`infrastructure/base/agent-gateway/llm.yaml:16-19`, append to the paragraph ending "is refused 403.": ` A repeated x-ar-model reads as a list since 1.7 and is refused 403 too (wire test).`

`infrastructure/base/agent-gateway/policies-identity.yaml:76` and `:135`: `(1.6 route_policies)` becomes `(route_policies)`; append to each comment block before `No response.body read`: `A header sent twice reads as a list since 1.7: the test fails and the 429 passes bare.`

- [ ] **Step 6: verify and commit**

```bash
python3 scripts/ci/gen-capabilities.py && python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
bash scripts/ci/tests/test-agent-capabilities-wire.sh | tail -1
git add scripts/ci infrastructure/base/agent-gateway
git commit -m "test(agent-gateway): refuse a repeated x-ar-model and pass a repeated rate-limit header"
```

Expected: `gen-capabilities: … is its profiles' rendering` twice, then `PASS` twice.

---

### Task 4: the denial reads `-32602` `unknown resource`

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (in the block added by Task 1)
- Modify: `scripts/ci/gen-capabilities.py:17-18`
- Modify: `infrastructure/base/agent-gateway/llm.yaml:13-14`
- Modify: `docs/runbooks/agent-factory/06-mcp.md:115-124`
- Modify: `scripts/ops/k8s/agentgateway-poc-checks.py:167,206` (message text only, if it names `Unknown tool`)

- [ ] **Step 1: assert the client answer and the proxy log**

After the `denied_id … (control)` line of Task 1:

```bash
grep -q -- '-32602' "$tmp/rpc.out" && echo "ok    a denied tool answers JSON-RPC -32602" \
  || fail "a denied tool does not answer -32602: $(head -c 300 "$tmp/rpc.out")"
grep -qi 'unknown tool' "$tmp/rpc.out" && fail "the denial still reads Unknown tool: update the runbook text to what it says now"
docker logs "$gw" 2>&1 | grep -q 'authorization denied for tool' \
  && echo "ok    the proxy log names the denied tool (#3710)" || fail "no 'authorization denied for tool' line in the proxy log"
```

The control call's reply is still in `$tmp/rpc.out` only if these lines sit directly after it: keep them before the next `denied_id`.

- [ ] **Step 2: run**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E '32602|proxy log|Unknown tool'`

Expected on 1.8.1: two `ok` lines. Copy the exact reply (`head -c 300 "$tmp/rpc.out"` printed by temporarily adding `cat "$tmp/rpc.out"`) and the exact log line into the PR description: the runbook quotes both.

- [ ] **Step 3: the text**

`scripts/ci/gen-capabilities.py:17-18`:

```python
the profile's order: the N7 grammar gate AG6 enforces. A tool no expression names is hidden from
tools/list and answers JSON-RPC -32602 `unknown resource`; the proxy logs
`mcp: authorization denied for tool: <name>` (agentgateway 1.7, #3710).
```

`infrastructure/base/agent-gateway/llm.yaml:13-14`: re-measure the sentence `which 1.6 answers 400 "model not specified"`. Run the transformation alone (the `budget` route of Task 3 has no model rule): `budget gpt-9` and read `$tmp/budget.out`. Since 1.7 error bodies carry no internal detail, so write what the reply says, e.g. `which the proxy answers 400 before any upstream call (llm/mod.rs finalize_request_model)`, dropping the quoted text if it changed.

`docs/runbooks/agent-factory/06-mcp.md:115-124`, replace the two paragraphs:

```markdown
A denied call answers like a missing tool: JSON-RPC error `-32602`, `unknown resource`, never a
permission error (ADR-0053). The proof that it was a denial is the proxy's log, since agentgateway 1.7
(#3710): `mcp: authorization denied for tool: <name>`. The second call is the control: the reviewer's
`Allow` list grants the same name, so its call must reach the server. `kubectl auth can-i get
pods/log` would check a pod *named* `log`; `--subresource=log` asks the real question.

Expected: the implementer's call answers `-32602`, and
`kubectl logs -n agent-gateway -l gateway.networking.k8s.io/gateway-name=agent-router --since=2m | grep 'authorization denied for tool'`
prints one line naming `get_kubernetes_logs`. No `matchExpressions` entry in `agentgateway-mcp-internal`
grants `implementer` this tool. The reviewer's call is not `-32602`: it reaches `flux-operator-mcp`,
whose RBAC then refuses `pods/log` in `agent-system` (the floor below); `no`;
```

Keep the rest of the paragraph (`yes for pods/log in flux-system …`) as it is.

- [ ] **Step 4: verify and commit**

```bash
grep -rn -i 'unknown tool' scripts/ci/gen-capabilities.py infrastructure/base/agent-gateway docs/runbooks/agent-factory/06-mcp.md
```

Expected: no line. (`docs/runbooks/agent-factory/27-six-tools-and-slack-acts.md` speaks of `maku mcp`, not the gateway: leave it.)

```bash
git add scripts docs/runbooks/agent-factory/06-mcp.md infrastructure/base/agent-gateway/llm.yaml
git commit -m "docs(agent-gateway): a denied MCP call answers -32602 and the proxy log names the tool"
```

---

### Task 5: an oversized body answers 413

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (after the cases of Task 3 Step 1)
- Modify: `scripts/ci/gen-capabilities.py:85-87` (`HEADER`), then regenerate `policy-capabilities.yaml:8-10`
- Modify: `infrastructure/base/agent-gateway/policy-frontend.yaml:3-5`
- Modify: `scripts/ci/flux-schema/assert-agent-gateway.py:102-105` (AG14's text)

- [ ] **Step 1: the case**

The wire config sets no frontend buffer, so the proxy's default (2 MiB) applies where the route rule reads the body:

```bash
python3 -c 'import json,sys; json.dump({"model": "tier-standard", "max_tokens": 8, "messages": [{"role": "user", "content": "x" * (3 << 20)}]}, open(sys.argv[1], "w"))' "$tmp/big.json"
: > "$tmp/upstream.jsonl"
big="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "http://127.0.0.1:$gw_port/v1/chat/completions" \
  -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' --data-binary "@$tmp/big.json")"
expect "a body above the buffer the rule reads within is refused 413 (1.8), not 403" "413" "$big"
[ -s "$tmp/upstream.jsonl" ] && fail "the oversized body reached the upstream" || echo "ok    the oversized body never reached the upstream"
```

- [ ] **Step 2: run and let the measurement decide**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'oversized|above the buffer'`

Expected on 1.8.1: `ok … refused 413` and `ok … never reached the upstream`. If the status is `403`, the old claim still holds: change the expected value to `403`, keep the "403 rather than 413" sentence, and only drop the `1.6` prefix in Step 3. Any 2xx is a regression: stop and report.

- [ ] **Step 3: the text (413 measured)**

`scripts/ci/gen-capabilities.py`, lines 85-88 of `HEADER`:

```python
# The rule parses the body (llm.requestModel replaces that in the adoption PR): a body above the
# frontend's 8Mi buffer, which the backend could not take either, is refused 413 since agentgateway 1.8
# (wire test); a gzip body with no x-ar-model, which the rule reads raw, is refused 403.
# Route rules add to the listener's; the listener's Require is repeated in case that changes.
```

and lines 93-95: `1.6's mcpAuthorization cannot read` becomes `mcpAuthorization cannot read`.

Then: `python3 scripts/ci/gen-capabilities.py --write`.

`infrastructure/base/agent-gateway/policy-frontend.yaml:3-5`, append: `A request body above it answers 413 "request body too large" since 1.8 (test-agent-capabilities-wire).`

`scripts/ci/flux-schema/assert-agent-gateway.py:102-105`: `and without it 1.6 buffers 2 MiB there and 32 MiB for the backend, so a long run's call would be refused that the backend could take` becomes `and without it the proxy buffers 2 MiB there and 32 MiB for the backend, so a long run's call would be refused 413 that the backend could take`.

- [ ] **Step 4: verify and commit**

```bash
python3 scripts/ci/gen-capabilities.py && bash scripts/ci/tests/test-agent-capabilities.sh
python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
git add scripts infrastructure/base/agent-gateway
git commit -m "docs(agent-gateway): an oversized body answers 413 on agentgateway 1.8"
```

Expected: no diff printed, `PASS`. `test-gen-capabilities.py` holds a golden of the file's policies, not of `HEADER`; if it fails on the header text, update its golden to the new four lines.

---

### Task 6: `/v1/models` keeps its 404

Since 1.7 the proxy renders the model catalog on `/v1/models`. The `directResponse` policies (`anthropic.yaml:87-101`, and `llm.yaml`'s `agentgateway-models-list`) must still answer.

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh:252-253`
- Modify: `infrastructure/base/agent-gateway/llm.yaml:129-130`, `infrastructure/base/agent-gateway/anthropic.yaml:57`

- [ ] **Step 1: strengthen the existing case**

Replace lines 252-253:

```bash
models="$(curl -s -o "$tmp/models.out" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/models" -H "authorization: Bearer $(cat "$tmp/$R.jwt")")"
expect "/v1/models keeps its 404: the rule does not target it" "404" "$models"
grep -q 'model listing is not served on agent-router' "$tmp/models.out" \
  && echo "ok    the 404 is the directResponse's, not the proxy's model catalog (1.7)" \
  || fail "/v1/models did not answer the directResponse body: $(head -c 200 "$tmp/models.out")"
grep -q 'claude-' "$tmp/models.out" && fail "/v1/models lists models: the catalog answered before the directResponse"
expect "/v1/models without a token is 401, before the 404" "401" \
  "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/models")"
```

- [ ] **Step 2: run**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'v1/models|directResponse'`

Expected: four `ok` lines (the `grep -q 'claude-'` line prints nothing when it holds). If the catalog answers (200 with a model list), the Exact-path rule no longer outranks the proxy's built-in handler: stop and report; the fix is a design question (the catalog would list provider models to a run), not a forced edit.

- [ ] **Step 3: comments**

`llm.yaml:129-130`: `The Exact match outranks /v1; a \`Models\` route type answers 501 on 1.6.0.` becomes `The Exact match outranks /v1 and the proxy's own model catalog (1.7 renders one on /v1/models): the wire test holds the 404.`

`anthropic.yaml:57`: append ` Since 1.7 the proxy would list its catalog here; the wire test holds the 404.`

- [ ] **Step 4: commit**

```bash
git add scripts/ci/tests/test-agent-capabilities-wire.sh infrastructure/base/agent-gateway/llm.yaml infrastructure/base/agent-gateway/anthropic.yaml
git commit -m "test(agent-gateway): hold the /v1/models 404 against the 1.7 model catalog"
```

---

### Task 7: `Stateless` cites #3622 only

#3834 (the session-key Secret overwritten) is fixed in 1.7.0; #3622 (an upstream dropping its session kills its tools) is open.

**Files:**
- Modify: `infrastructure/base/agent-gateway/mcp.yaml:28-29`, `:33`
- Modify: `scripts/ci/tests/test-agent-mcp-scope.sh:117`

- [ ] **Step 1: the failing check**

```bash
grep -rn '3834' infrastructure/base scripts/ci
```

Expected now: `mcp.yaml:28` and `test-agent-mcp-scope.sh:117`. (`infrastructure/aws-0/agentgateway-poc/mcp.yaml:10` is the PoC's record: leave it.)

- [ ] **Step 2: the edits**

`mcp.yaml:28-30`:

```yaml
    # Works around #3622 (one upstream dropping its session kills its tools,
    # open). #3834, the other reason until 1.7.0, is fixed.
    sessionRouting: Stateless
```

`mcp.yaml:33`: `Explicit, since 1.6 CRDs store no default.` becomes `Explicit: the CRDs store no default.`

`test-agent-mcp-scope.sh:117`:

```python
        errors.append("agent-mcp backend: sessionRouting must be Stateless (#3622)")
```

- [ ] **Step 3: verify and commit**

```bash
grep -rn '3834' infrastructure/base scripts/ci; bash scripts/ci/tests/test-agent-mcp-scope.sh | tail -1
git add infrastructure/base/agent-gateway/mcp.yaml scripts/ci/tests/test-agent-mcp-scope.sh
git commit -m "docs(agent-gateway): stateless MCP routing works around #3622 only"
```

Expected: no `3834` line; `PASS`.

---

### Task 8: every other "1.6" in a gate, a suite or a manifest

`grep -rn "1\.6" scripts/ infrastructure/base/agent-gateway infrastructure/base/agentgateway`, minus prices and unrelated numbers, leaves these. The rule: a sentence that states a behaviour still true on 1.8.1 loses its version ("1.6 X" becomes "the proxy X"); a sentence that states a behaviour 1.7 or 1.8 changed is rewritten by the task that re-measures it; a dated measurement keeps its version.

| File:line | Today | Action |
|---|---|---|
| `scripts/ci/tests/test-agent-cost-rules.sh:83` | "measured on agentgateway 1.6" | re-run the cache wire suite (Task 2 Step 5); if the numbers are identical, write "measured on agentgateway 1.6, same on 1.8.1" |
| `scripts/ci/tests/test-agent-capabilities-wire.sh:8-10` | "agentgateway 1.6 has no llm.requestModel where a route's authorization runs" | "The rule parses the body where a route's authorization runs (llm.requestModel is the adoption PR's)" |
| `scripts/ci/tests/test-agent-gateway-cache-wire.sh:5,155,257` | "the one field 1.6…", "the v1.6.0 binary", "(1.6 measured…)" | line 155: "the pinned binary"; lines 5 and 257: keep if the suite's numbers are unchanged, with ", same on 1.8.1" |
| `scripts/ci/gen-capabilities.py:32,73,85,88,93` | five "1.6" | done in Tasks 3 and 5; line 32: "mcpAuthorization cannot read arguments" |
| `scripts/ci/flux-schema/assert-agent-gateway.py:27,33,73,81,87,104,122,200,595,914` | docstring and messages | drop the version ("1.6 keeps" → "the proxy keeps"; `:122` "1.6 CRDs store no defaults" → "The CRDs store no defaults"; `:595` and `:914` messages: "(openai is for the OpenAI API only)", "the proxy sends `/`"); `:200` keeps "(the adoption PR moves this to llm.requestModel)" |
| `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:278,438,771` | case names | `:278`, `:438`: "(the CRD stores no default)"; `:771`: "llm.requestModel, which the committed rule does not use yet, fails" |
| `scripts/ci/tests/test-agent-observability.py:202` | "agentgateway 1.6 emits the left-hand ones" | verify against the v1.8.1 source (`crates/agentgateway/src/telemetry/log.rs` at the tag): if the names are unchanged, "agentgateway emits"; if one changed, stop: U3 gives metric and log changes to the observability design |
| `scripts/ci/tests/test-check-site-contract.py:126` | fixture text `Uses agentgateway v1.6.0.` | leave: a fixture string, not a pin |
| `infrastructure/base/agentgateway/helmrelease.yaml:26` | done in Task 2 | |
| `infrastructure/base/agent-gateway/llm.yaml:13,35,130` | | `:13` Task 4, `:130` Task 6, `:35`: `1.6:` becomes `Since 1.6:` |
| `infrastructure/base/agent-gateway/anthropic.yaml:3` | "(1.6, llm/anthropic_tests.rs)" | 1.7 forwards the client's `anthropic-version` instead of replacing it: "sets anthropic-version when the client sends none (since 1.7 a client's own value is forwarded)". The providers wire suite must still pass; if it asserts the header value, read its failure before editing |
| `infrastructure/base/agent-gateway/mistral.yaml:40` | "(v1.6, still v1.7)" | run `test-agent-gateway-providers-wire.sh`; if the Mistral case is unchanged, "(v1.6 through v1.8.1)" |
| `infrastructure/base/agent-gateway/mcp.yaml:33` | Task 7 | |
| `infrastructure/base/agent-gateway/policies-identity.yaml:76,135` | Task 3 | |
| `infrastructure/base/agent-gateway/policy-budgets.yaml:35` | "(1.6 waits up to 10s first)" | keep the version: not re-measured offline; add it to the live checklist (Task 11) |
| `infrastructure/base/agent-gateway/parameters.yaml:33` | "1.6 buffers up to 32 MiB per LLM request with no aggregate cap (#3184)" | #3184 is open: "The proxy buffers up to 32 MiB per LLM request with no aggregate cap (#3184). Since 1.8 a retried body is buffered up to that limit too; no route here sets a retry." Confirm with `grep -rn 'retry' infrastructure/base/agent-gateway/*.yaml` (expected: no policy) |
| `infrastructure/base/agent-gateway/vmpodscrape.yaml:33,47,56,86,100,109` | metric names "1.6 observes / names" | leave: U3, the observability design owns metric names |
| `infrastructure/base/agent-gateway/policy-capabilities.yaml:8,11,16` | generated | follows `HEADER` |

**Files:** those in the table.

- [ ] **Step 1: apply the table**, one file at a time, re-running that file's suite after each (`python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | tail -1` for the gate, `python3 scripts/ci/tests/test-agent-observability.py | tail -1`, the wire suites).

- [ ] **Step 2: the sweep is complete**

```bash
grep -rn "1\.6" scripts/ infrastructure/base/agent-gateway infrastructure/base/agentgateway \
  | grep -v -E 'maku-gateway-render|prices|price-drift|model-catalog|policy-budgets.yaml:(4|5)|model-gateway/|comparison|harness-trial|slack-bindings|vmpodscrape|site-contract|cost-rules|cache-wire|mistral.yaml|policy-budgets.yaml:35|Since 1\.6'
```

Expected: no line.

- [ ] **Step 3: commit**

```bash
git add scripts infrastructure/base
git commit -m "docs(agent-gateway): drop the 1.6 qualifier from behaviour re-measured on 1.8.1"
```

---

### Task 9: one probe call speaks 2026-07-28

`scripts/ops/k8s/agent-probe-mcp.sh` and `agentgateway-poc-checks.py` keep speaking 2025-06-18 (the gateway translates). One new call uses the stateless revision: `server/discover`, no session, `Mcp-Method` header; `Mcp-Name` when the params carry a `name`.

**Files:**
- Modify: `scripts/ops/k8s/agent-probe-mcp.sh:3,26-39`
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (one case)

- [ ] **Step 1: the wire case first**

After the `tools/list passes the rule` block (line 285):

```bash
# One call in the 2026-07-28 revision: stateless, no initialize, the method in a header too.
d="$(curl -s -o "$tmp/discover.out" -w '%{http_code}' --max-time 20 "http://127.0.0.1:$gw_port/mcp" \
  -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' -H 'mcp-protocol-version: 2026-07-28' -H 'mcp-method: server/discover' \
  -d '{"jsonrpc": "2.0", "id": 9, "method": "server/discover", "params": {}}')"
expect "server/discover in the 2026-07-28 revision answers 200 with no session" "200" "$d"
grep -q '"result"' "$tmp/discover.out" && echo "ok    server/discover returns a result" \
  || fail "server/discover returned no result: $(head -c 300 "$tmp/discover.out")"
```

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep discover`. Expected on 1.8.1: two `ok` lines. If the gateway answers 4xx, read `$tmp/discover.out` and the upstream [spec compatibility page](https://agentgateway.dev/docs/kubernetes/latest/documentation/mcp/spec-compatibility/) for the request shape it wants (the `params` or `_meta` fields), fix the request, and use the same shape in Step 2.

- [ ] **Step 2: the probe**

`agent-probe-mcp.sh:3`: `# usage: agent-probe-mcp.sh <public|internal|internal-reviewer> <method> [params-json] [port]` gains a line below it:

```sh
# The method `server/discover` is sent in the 2026-07-28 revision instead: one stateless request, no
# initialize and no session, with the Mcp-Method header (and Mcp-Name when params carry a name).
```

After line 26 (`ACCEPT=…`):

```sh
if [ "$METHOD" = server/discover ]; then
  NAME=$(printf '%s' "$PARAMS" | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  set -- -H "mcp-method: $METHOD"
  [ -n "$NAME" ] && set -- "$@" -H "mcp-name: $NAME"
  curl -s -m 20 -w '\nHTTP %{http_code}\n' -H @"$AUTH" -H "$ACCEPT" -H 'content-type: application/json' \
    -H 'mcp-protocol-version: 2026-07-28' "$@" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"$METHOD\",\"params\":$PARAMS}" "$URL"
  exit 0
fi
```

- [ ] **Step 3: verify and commit**

```bash
sh -n scripts/ops/k8s/agent-probe-mcp.sh && grep -c 'Bearer \$' scripts/ops/k8s/agent-probe-mcp.sh
git add scripts/ops/k8s/agent-probe-mcp.sh scripts/ci/tests/test-agent-capabilities-wire.sh
git commit -m "feat(ops): probe the agents' MCP route once in the 2026-07-28 revision"
```

Expected: no syntax error, and `0`: the token still reaches curl through `-H @"$AUTH"`, never its argv (the host's `test-no-secret-argv.sh`, run by `task check`, guards that class).

---

### Task 10: the `maku-gateway` chart's rendered CEL

`scripts/ci/tests/flux-schema/maku-gateway-render.yaml` is the committed render of Maku's chart for the model gateway. Not verified by the spec: whether it holds the header and body patterns the 1.7 change touches.

**Files:** none in this repository unless Step 2 finds nothing to report (then none at all).

- [ ] **Step 1: list every header and body read**

```bash
grep -n -E 'headers\[|json\(request\.body\)|request\.body|llmRequest|requestModel' scripts/ci/tests/flux-schema/maku-gateway-render.yaml | cut -c1-220
```

Known today: `response.headers["x-ratelimit-limit"]` and `["x-ratelimit-reset"]` at lines 775-776, 838-839, 901-902 (the budget 429 message, the same expression as `policies-identity.yaml`). Record the full list in the PR description.

- [ ] **Step 2: judge each**

| Pattern | Verdict |
|---|---|
| `default(response.headers["x-ratelimit-…"], …)` in the 429 message | covered by Task 3 Step 4's result: the gateway's own 429 carries each header once |
| `request.headers["…"]` used with `in [...]` or `==` | a list fails the test: fail-closed, no change |
| `request.headers["…"]` concatenated, passed to a function, or used as a rate-limit descriptor or route key | affected: a repeated header changes the value's type |

- [ ] **Step 3: if a pattern is affected**

Do not edit the render or patch the release here. Open a Maku issue titled `maku-gateway: <policy name> reads a repeated header as a list on agentgateway 1.7+`, with the file, the line of `charts/maku-gateway/templates/` that renders it, and the wire case that shows it. This PR then waits for the Maku release and a chart bump (`infrastructure/base/agent-gateway/model-gateway/`), or the owner rules that the exposure is acceptable; say which in the PR description.

- [ ] **Step 4: the chart's own proxy pin**

```bash
grep -n -E 'agentgateway:v|tag: v1\.' scripts/ci/tests/flux-schema/maku-gateway-render.yaml infrastructure/base/agent-gateway/model-gateway/*.yaml | head
```

If the model gateway's `AgentgatewayParameters` pins its own proxy image at v1.6.0, the controller bump leaves that data plane on 1.6.0 with a 1.8.1 controller. Report the line in the PR description: moving it is a Maku chart value or a Maku PR, by the same rule.

No commit for this task.

---

### Task 11: the live checklist in runbook 06

**Files:**
- Modify: `docs/runbooks/agent-factory/06-mcp.md` (new section before `## Results`, line 145)

- [ ] **Step 1: add the section**

```markdown
## Live checklist: agentgateway 1.8.1 (written 2026-12-03, not yet run)

Run on the next live cluster, after the release that carries the v1.8.1 pins reconciles. Offline, the
wire tests already hold each line against the real proxy (`scripts/ci/tests/test-agent-capabilities-wire.sh`).

| # | Check | Command | Expected |
|---|---|---|---|
| U1 | The controller and both proxies run v1.8.1 | `kubectl get pods -n agentgateway-system -o jsonpath='{..image}'`; `kubectl get pods -n agent-gateway -o jsonpath='{range .items[*]}{.metadata.name}{" "}{..image}{"\n"}{end}'` | the two digests of `helmrelease.yaml` and `parameters.yaml`. A proxy still on v1.6.0: touch the Gateway (`kubectl annotate gateway -n agent-gateway agent-router bump=$(date +%s) --overwrite`) |
| U2 | The CRD release fits | `flux get helmrelease -n agentgateway-system agentgateway-crds` | `Ready=True` (v1.8.0 failed here: 1 MiB Secret) |
| U3 | Every policy is accepted | `kubectl get agentgatewaypolicy -A -o json \| jq -r '.items[] \| select(any(.status.ancestors[]?.conditions[]?; .type=="Accepted" and .status!="True")) \| .metadata.name'` | no line |
| U4 | A denied tool | Step 5's first call | `-32602`, and one `authorization denied for tool` log line |
| U5 | A denied tool with an invalid `id` | Step 5's first call with `"id":"7 "`, then `null`, then `{"n":7}` (edit `/tmp/mcp.sh` line 35 on the probe) | refused each time; no `get_kubernetes_logs` line in `kubectl logs -n agent-system deploy/flux-operator-mcp --since=2m` |
| U6 | `/v1/models` | `kubectl exec -n agents agent-probe -c probe -- sh -c 'curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $(cat /var/run/secrets/probe/internal/token)" http://agent-router.agent-gateway.svc.cluster.local:8081/v1/models'` | `404` |
| U7 | The 2026-07-28 revision | `kubectl exec -n agents agent-probe -c probe -- sh /tmp/mcp.sh internal server/discover` | `HTTP 200` and a `result` |
| U8 | The liveness probe is the post-renderer's | `kubectl get deploy -n agentgateway-system agentgateway -o jsonpath='{.spec.template.spec.containers[0].livenessProbe.httpGet.path}'` | `/readyz` |
| U9 | A budget outage admits the call | runbook 04's store-outage step | the wait before admission, recorded (`policy-budgets.yaml` says 10 s on 1.6) |

Until Maku's cluster tools ship, the probe is the only caller of this path (see the note at the top).
```

- [ ] **Step 2: verify and commit**

```bash
./scripts/ci/validate-links.sh 2>&1 | tail -2; ./scripts/ci/verify-doc-paths.sh 2>&1 | tail -2
git add docs/runbooks/agent-factory/06-mcp.md
git commit -m "docs(runbooks): add the agentgateway 1.8.1 live checklist to runbook 06"
```

Expected: both scripts report no broken link and no missing path.

---

### Task 12: `task check`, and the pull request

- [ ] **Step 1: rebase and run the evidence**

```bash
git fetch origin && git rebase origin/main
docker info >/dev/null && task check 2>&1 | tee /tmp/claude-task-check-bump.log | tail -40
```

Expected: exit 0. In the log, `test-agent-capabilities-wire`, `test-agent-gateway-cache-wire` and `test-agent-gateway-providers-wire` each end in `PASS`, never `SKIP`.

- [ ] **Step 2: run pre-commit** as the repository's hooks define it (`pre-commit run --from-ref origin/main --to-ref HEAD`). Expected: all hooks pass.

- [ ] **Step 3: open the PR** titled `feat(agentgateway): bump to v1.8.1`, in English, with:
  - the four digests and the command that printed each;
  - "Before (v1.6.0)" and "After (v1.8.1)" lines of the invalid-`id` cases;
  - the measured replies of Tasks 4, 5 and 6;
  - the list of Task 10 and its verdicts;
  - the tail of `task check`;
  - "Live proof: runbook 06, checklist U1 to U9, next live session (U4)."

## Self-review against the spec

| Spec row | Task |
|---|---|
| Four pins | 2 |
| Repeated header | 3 |
| `-32602` `unknown resource` | 4 |
| 413 | 5 |
| `/v1/models` 404 | 6 |
| `Stateless` cites #3622 only | 7 |
| No liveness probe, post-renderer stays | 2 (Step 3) |
| New invalid-`id` test | 1 |
| `maku-gateway` chart check | 10 |
| One 2026-07-28 probe call | 9 |
| Live checklist in runbook 06 | 11 |
| Gates and suites that pin "1.6" | 2 (fixture), 8 |
