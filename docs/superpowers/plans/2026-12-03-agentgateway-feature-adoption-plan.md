# agentgateway 1.8 Feature Adoption: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Adopt four agentgateway 1.7/1.8 features on the agents' gateway: the typed model variable (A1), guardrails on MCP tool calls and output (A2), conditional MCP targets (A3) and a per-run rate limit on `tools/call` (A4), all rendered from the capability profiles.

**Architecture:** `scripts/ci/gen-capabilities.py` stays the only writer of `policy-capabilities.yaml` and of the lines it owns in `mcp.yaml`; it gains three renderings (a guardrail policy, a rate-limit policy per MCP route, a `condition` per target). `test-agent-capabilities.sh` re-renders and fails on any hand edit, as today. Each feature gets one case in `test-agent-capabilities-wire.sh`, which runs the real v1.8.1 proxy standalone: the wire case is written first, because three CEL facts (below) are only knowable from the proxy.

**Tech Stack:** Python 3 with PyYAML, Bash, Docker, agentgateway v1.8.1 CRDs (`agentgateway.dev/v1alpha1`), Flux.

**Spec:** [`docs/superpowers/specs/2026-12-03-agentgateway-1-8-upgrade-design.md`](../specs/2026-12-03-agentgateway-1-8-upgrade-design.md), section "PR 2: the adoption". Decisions U1 to U5 are fixed.

## Global Constraints

- **Order (U1):** this PR starts from a `main` that holds the bump (`2026-12-03-agentgateway-1-8-1-bump-plan.md`). Check first: `grep -n 'tag: v1.8.1' infrastructure/base/agent-gateway/parameters.yaml` prints one line. If not, stop.
- **Worktree:** from a freshly fetched `origin/main`, after `mise trust`. Never override `HOME`.
- **Generated, not hand-written:** A1 to A4 are rendered by `python3 scripts/ci/gen-capabilities.py --write`. Never edit `policy-capabilities.yaml`, a `matchExpressions` list or a target's `condition:` by hand.
- **Values (spec):** 60 `tools/call` per minute per run, burst 20, key `jwt.sub`.
- **Not adopted (spec):** token exchange, cross-app access, MCP Apps, `AgentgatewayModel`, tasks and skills federation, the `outcome` label and `upstreamCalls` (U3).
- **`preserveToken` stays off** on every listener (gate AG4).
- **Evidence (U4):** `task check` exits 0 and `test-agent-capabilities-wire.sh` prints `PASS` on a running Docker daemon, never `SKIP`.
- **Commits:** conventional, in English, no trailers.

## Field names, read from the v1.8.1 CRDs and schema

| Feature | Kubernetes field (CRD) | Standalone key (wire test) |
|---|---|---|
| A2 | `AgentgatewayPolicy.spec.backend.mcp.guardrails.processors[]`: `methods` (map of method → `Request`\|`Response`\|`Full`\|`Off`), `expression.condition`, and exactly one of `expression.reject`, `expression.transform`; at most 16 processors | `policies.mcpGuardrails.processors[]`: `kind: expression`, `methods`, `condition`, `reject` or `transform` |
| A3 | `AgentgatewayBackend.spec.mcp.targets[].condition` (CEL, per request; `mcp.target.name` available) | `backends[].mcp.targets[].condition` |
| A4 | `AgentgatewayPolicy.spec.traffic.rateLimit.conditional[]`: `condition`, `policy.local[]`: `requests`, `unit` (`Seconds`\|`Minutes`\|`Hours`), `burst`, `key` | `policies.localRateLimit.conditional[]`: `condition`, `maxTokens`, `tokensPerFill`, `fillInterval`, `type: requests`, `key` |
| A1 | CEL `llm.requestModel` ("extracted from the incoming URL or body, before provider overrides"; since 1.7 available to route-level request policies) | same |

CEL variables used: `mcp.params` (request-phase guardrails), `mcp.result` (response-phase guardrails), `mcp.methodName` (request policies on an MCP route), `jwt.aud`, `jwt.sub`. Functions used: `with`, `merge`, `map`, `has`, `exists`, `lowerAscii`, `regexReplaceAll`, `string`. The standalone phase spellings (`request`/`response` or `Request`/`Response`) are read from `gh api -H 'Accept: application/vnd.github.raw' 'repos/agentgateway/agentgateway/contents/schema/config.md?ref=v1.8.1' | grep -n 'mcpGuardrails.processors\[\].methods'` before the first wire run.

There is no shadow or dry-run mode for a local rate limit in 1.8.1 (no such CRD field): A4 is enforced from the first deploy. The spec says "in shadow first where the feature allows it"; it does not. The value is revisited after the first live session.

## Implementation measurements (2026-12-03, offline)

- Task 1 baseline: with `json(request.body).model`, a gzip Chat Completions body without `x-ar-model` answered `403`; a body above the 8 MiB frontend buffer answered `403`.
- Task 1 adopted: with `llm.requestModel`, the same gzip body answered `200` and reached the expected alias; the oversized body answered `413`. The no-model, repeated-header and header-precedence regression cases all passed on the real v1.8.1 proxy.
- Tasks 1-4 executed offline on 2026-12-03. Tasks 5-6 were completed on 2026-12-06 after network artifact retrieval was authorized; their measurements appear below.
- Task 2 F1: `jwt.aud` is readable in request guardrails on v1.8.1. All six Secret-shaped inputs, including list and object values, answered HTTP 200 with `isError: true`; the fake server saw no call. Prefixed `flux-operator-mcp_get_kubernetes_resources` calls matched the generated two-spelling condition, so F2 needed no fallback.
- Task 2 CEL: `string(x) == x` raised `guardrail check failed` for lists and objects. `type(x) != string || x.lowerAscii() in [...]` produced the explicit tool error instead. The standalone config loader treats `$1` as an environment reference, so only the wire harness escapes `$` as `$$`; generated Kubernetes expressions retain `$1`.
- Task 2 masks: compared offline with Maku's local gitleaks v8.30.1 config. GitHub and AWS prefixes/lengths match. The private-key body minimum is 64 characters, generic key/value secrets require at least 10, and JWT padding is capped at two characters; bearer tokens remain deliberately stricter at 20. No Maku files changed.
- Task 3 F3: `jwt.aud` is readable in target conditions on v1.8.1. Before adoption, the excluded implementer caused `initialize`, `notifications/initialized` and `tools/list` at flux-operator-mcp; with conditions, it caused zero backend requests, while the reviewer still reached the target. FailOpen and all guardrail cases stayed green.
- Task 3 regression fixture: the invalid-ID bypass case now uses a reviewer's denied `not_granted` tool on its included flux-operator-mcp target. Using the implementer's excluded target would fail earlier with `failed to send message`, bypassing the mcpAuthorization behavior this regression must measure.
- Task 4: the standalone proxy rejects a local bucket whose `maxTokens` is below `tokensPerFill`. Burst-only capacity 20 with refill 60 failed at startup; `maxTokens = requests + burst = 80` was accepted. On the real proxy, exactly 80 calls passed and the next five returned HTTP 200 tool errors without reaching the server. `tools/list` remained available and another `jwt.sub` had its own bucket. The controller translation itself was not available offline; the wire harness reads its measured capacity from the rendered standalone config.
- Task 4 budgets: `token-budgets` is Gateway-scoped and remains the LLM token budget. The new MCP route limit is request-counted and does not replace that LLM budget. Local MCP limits have no shadow mode and are enforced immediately.
- Task 5 completed with network access on 2026-12-06: flux-operator-mcp v0.64.0 (chart digest `sha256:e91bd4ccfe3ba68717e4d4cd0d19fb966aa402c5c78d3989a7bc973eac9533ed`), mcp-victoriametrics v1.22.0 and mcp-victorialogs v1.11.0 were measured from their real images. Every granted tool remains; new tools, documentation resources and prompts stay unauthorized. Flux's new skill resources likewise stay unauthorized. The chart still renders `--read-only=true` from `readonly: true`.
- Flux v0.64.0 does not state 2026-07-28 support in its release notes. A direct initialize requesting that revision negotiated 2025-11-25; the gateway's translated 2026-07-28 `server/discover` remains live check U7 rather than a claimed native server capability.
- Task 6 F29: with `MCP_HEARTBEAT_INTERVAL` absent, mcp-victoriametrics v1.22.0 and mcp-victorialogs v1.11.0 each sent two JSON-RPC `ping` requests in 75 seconds on the initialized GET stream (HTTP 200). Both switches therefore remain `0`, with the measurements recorded in their comments.
- Task 7: the live checklist contains A1-A6 and A4b. A5 now names the three adopted server versions; F29 records the offline decision to keep both switches.

## Three facts the wire test decides

| # | Question | If yes (planned form) | If no (fallback, written in the task) |
|---|---|---|---|
| F1 | Is `jwt.aud` readable in a guardrail `condition`? | one refusal processor per role and constrained tool | one processor per constrained tool, and the generator refuses profiles of one class that disagree on a tool's `when` |
| F2 | Under `prefixMode: Always`, is `mcp.params.name` the client's `<target>_<tool>` or the bare tool? | the condition accepts both spellings | (same form covers both) |
| F3 | Is `jwt.aud` readable in a target `condition`? | conditions name audiences | A3 is not adoptable from profiles: drop Task 3, say so in the PR, keep the other three |

## File map

| File | Change |
|---|---|
| `scripts/ci/gen-capabilities.py` | `EFFECTIVE_MODEL`; `target_condition`, `refusal`, `mask_transform`, `rate_limit` renderings; `argument_rule` removed |
| `scripts/ci/tests/test-gen-capabilities.py` | goldens for each rendering; the P3 block (lines 210-250) moves to the guardrail |
| `scripts/ci/tests/test-agent-capabilities-wire.sh` | harness maps the three renderings to standalone; cases per feature |
| `scripts/ci/tests/test-agent-mcp-scope.sh:170-207` | P3 frozen set read from the guardrail |
| `scripts/ci/flux-schema/assert-agent-gateway.py:199-202,301-310,623-646` | AG14's `EFFECTIVE_MODEL`; AG6 judges the guardrail and the rate limit |
| `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:174,771,868-887` | fixtures and cases follow |
| `infrastructure/base/agent-gateway/mcp.yaml`, `policy-capabilities.yaml`, `profiles/*.yaml` (comment line 3) | regenerated; profile comment text |
| `flux/sources/ocirepo-flux-operator-mcp.yaml:13`, `infrastructure/base/agent-mcp/flux-operator-mcp-helmrelease.yaml:24-30`, `mcp-victoriametrics.yaml:37,47-52`, `mcp-victorialogs.yaml:38,46-51` | MCP server versions; the ping switch |
| `docs/runbooks/agent-factory/06-mcp.md` | checklist rows for A1 to A4 |

---

### Task 1 (A1): the model rule reads `llm.requestModel`

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh:4-11` (header comment), after line 250 (new cases)
- Modify: `scripts/ci/gen-capabilities.py:20-26,72-76,81-88`
- Modify: `scripts/ci/tests/test-gen-capabilities.py:184`
- Modify: `scripts/ci/flux-schema/assert-agent-gateway.py:94-105,199-202`
- Modify: `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:771-773`
- Modify: `infrastructure/base/agent-gateway/llm.yaml:16-19`
- Regenerate: `infrastructure/base/agent-gateway/policy-capabilities.yaml`

**Interfaces:**
- Produces: `gen.EFFECTIVE_MODEL == '("x-ar-model" in request.headers ? request.headers["x-ar-model"] : llm.requestModel)'`, and the same string as `EFFECTIVE_MODEL` in the gate. `x-ar-model` still wins (P4): the backends' `model` transformation (`llmRequest.model`, AG12) is not changed.

- [x] **Step 1: the wire case that separates the two forms**

A gzip body with no `x-ar-model` is refused 403 today because the rule reads the body raw. After line 250:

```bash
printf '%s' '{"model": "tier-standard", "max_tokens": 8, "messages": [{"role": "user", "content": "hi"}]}' | gzip > "$tmp/llm.gz"
gzllm() {  # gzllm <alias in the gzip body is tier-standard> [curl args]: status
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/chat/completions" \
    -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' -H 'content-encoding: gzip' \
    "$@" --data-binary "@$tmp/llm.gz"
}
GZ="$(gzllm)"
case "$GZ" in
  200) echo "ok    a gzip body with an allowed model passes: the rule reads llm.requestModel, not the raw body (200)" ;;
  403) echo "ok    a gzip body with no x-ar-model is refused 403: the proxy does not decode it before the rule" ;;
  *) fail "a gzip body answered $GZ: neither the model's 200 nor the rule's 403" ;;
esac
echo "$GZ" > "$tmp/gz.status"
expect "a body with no model is still refused 403 (llm.requestModel is absent)" "403" "$(nomodel $R)"
```

The existing cases (lines 236-251) are the regression set: every one must hold on the new form.

- [x] **Step 2: run on the committed form**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'gzip body|no model'`
Expected: `ok … refused 403 …` for gzip (the raw-body form), `ok` for the no-model case.

- [x] **Step 3: the generator's golden first**

`scripts/ci/tests/test-gen-capabilities.py:184`, replace the first line of the golden string:

```python
      '("x-ar-model" in request.headers ? request.headers["x-ar-model"] : llm.requestModel).with(m, '
```

Run: `python3 scripts/ci/tests/test-gen-capabilities.py 2>&1 | grep -E 'FAIL|model rule binds'`
Expected: `FAIL … a model rule binds the effective model once …`.

- [x] **Step 4: the generator**

`scripts/ci/gen-capabilities.py:72-76`:

```python
# The model a call reaches: the identity proxy's pin when present (P4), else llm.requestModel, which
# agentgateway exposes to route-level request policies since 1.7 (measured on 1.8.1: wire test). A header
# sent twice reads as a list, which is in no model list: refused. AG12 pins the backends' `model`
# transformation to the same header.
EFFECTIVE_MODEL = '("x-ar-model" in request.headers ? request.headers["x-ar-model"] : llm.requestModel)'
```

In `HEADER`, replace the four lines that start `# The rule parses the body` … `# Route rules add to the listener's; …` (written by the bump) with:

```python
# The rule reads llm.requestModel, typed by the proxy (agentgateway 1.7+): no body parsing here. A body
# above the frontend's 8Mi buffer answers 413.
# Route rules add to the listener's; the listener's Require is repeated in case that changes.
```

If Step 6 measures `403` for the gzip case, add to the first of those lines: ` A gzip body with no x-ar-model is refused 403: the proxy does not decode it before the rule.` If it measures `200`, add nothing.

Docstring lines 20-26: `else the body's` becomes `else llm.requestModel (the body's model as the proxy parses it)`; `(the /v1/models 404, which has no body to read)` becomes `(the /v1/models 404, which carries no model)`.

- [x] **Step 5: the gate and its cases**

`scripts/ci/flux-schema/assert-agent-gateway.py:199-202`:

```python
# AG14: the model a call reaches, read where the route's authorization runs: the header MODEL_ALLOWLIST
# reads, else llm.requestModel (route-level since agentgateway 1.7).
EFFECTIVE_MODEL = (f'("{MODEL_HEADER}" in request.headers ? request.headers["{MODEL_HEADER}"] '
                   f": llm.requestModel)")
```

Docstring lines 98-105: `carries no authorization that reads the body: its GET would be refused 403 before its 404` stays true (a GET has no model; the rule errors). Keep the `maxBufferSize` requirement: the federated MCP `tools/list` needs it (`policy-frontend.yaml:3-5`); reword its reason from "the rule reads the body within it" to "the proxy parses the model within it, and a federated tools/list needs it".

`scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:771-773`, invert the case:

```python
expect("the body-parsing form, which llm.requestModel replaced, fails", lambda o: caps(o, "public")["policy"]["matchExpressions"]
       .__setitem__(1, caps(o, "public")["policy"]["matchExpressions"][1]
                    .replace(gate.EFFECTIVE_MODEL, '("x-ar-model" in request.headers ? request.headers["x-ar-model"] : json(request.body).model)')),
       "AG14", "one model Require")
```

The fixtures of that file build their model rule from `gate.EFFECTIVE_MODEL` or a literal: `grep -n 'json(request.body)' scripts/ci/tests/flux-schema/test-assert-agent-gateway.py` and replace each literal left with `llm.requestModel`.

- [x] **Step 6: regenerate and run everything**

```bash
python3 scripts/ci/gen-capabilities.py --write
python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | tail -1
bash scripts/ci/tests/test-agent-capabilities-wire.sh | tee /tmp/claude-wire-a1.log | tail -1
grep -E 'gzip body' /tmp/claude-wire-a1.log
```

Expected: `wrote infrastructure/base/agent-gateway/policy-capabilities.yaml`, three `PASS`. Every case of lines 236-251 is `ok`: in particular `a model it does not name is refused 403, upstream untouched`, `x-ar-model wins over the body`, `an unknown name is refused before the transformation's 400`, `a body with no model is refused 403`, `an empty x-ar-model is refused 403`. If every call is refused 403, `llm.requestModel` is not populated where the rule runs on this route shape: stop, revert this task and report (the spec's premise fails; A2 to A4 do not depend on it).

Write the gzip line's outcome into `HEADER` (Step 4) and `infrastructure/base/agent-gateway/llm.yaml:18-19` (`The rule reads the raw body, so a gzip request with no x-ar-model is refused 403.` becomes either `The rule reads llm.requestModel, so a gzip request passes like any other.` or `The rule reads llm.requestModel; a gzip request with no x-ar-model is still refused 403.`), then `--write` again.

- [x] **Step 7: commit**

```bash
git add scripts infrastructure/base/agent-gateway
git commit -m "feat(agent-gateway): judge the model on llm.requestModel instead of parsing the body"
```

---

### Task 2 (A2): guardrails replace the HTTP-403 Secret rule

Today a profile's `{name, when}` renders a route-level `Require` in `capabilities-mcp-internal` (`policy-capabilities.yaml:73-91`): a call carrying `kind: Secret` answers HTTP 403. It becomes two kinds of processor on the `agent-mcp` backend:

1. **Request, `tools/call`:** refuse the excluded argument values with a tool error (`isError: true`, HTTP 200): the harness's MCP client sees a failed call, not a broken transport.
2. **Response, `tools/call`:** mask secret-shaped values in every text block of `mcp.result.content`.

**Mask patterns, and their source.** The platform's redaction is Maku's `internal/redact` (read-only at `/home/smana/Sources/maku/.worktrees/direct-mcp/internal/redact/redact.go`): it applies gitleaks' default rules (`github.com/zricethezav/gitleaks/v8 v8.30.1` in Maku's `go.mod`) and its test pins four (`redact_test.go:53-56`): `github-app-token`, `github-pat`, `jwt`, `private-key`. A CEL guardrail cannot run gitleaks, so the generator holds a short table: those four, plus the three shapes the spec names that gitleaks covers under other rule ids (`aws-access-token`, bearer tokens and `password=`/`token=` pairs under `generic-api-key` and `curl-auth-header`). Each regex below is the gitleaks rule's shape reduced to the Rust `regex` syntax the proxy uses (no look-around, POSIX classes instead of `\s` so the CEL string needs no escape, no single or double quote so the YAML and CEL quoting hold). Before committing, open gitleaks v8.30.1's `config/gitleaks.toml` (`gh api -H 'Accept: application/vnd.github.raw' 'repos/gitleaks/gitleaks/contents/config/gitleaks.toml?ref=v8.30.1'`) and check each row's prefix and length against the rule of that id; correct a row that is looser than its rule.

| Rule id | Regex | Replacement |
|---|---|---|
| `private-key` | `-----BEGIN[ A-Z0-9_-]*PRIVATE KEY( BLOCK)?-----[^-]+-----END[ A-Z0-9_-]*PRIVATE KEY( BLOCK)?-----` | `[MASKED:private-key]` |
| `github-app-token` | `(ghu\|ghs)_[0-9a-zA-Z]{36}` | `[MASKED:github-app-token]` |
| `github-pat` | `ghp_[0-9a-zA-Z]{36}` | `[MASKED:github-pat]` |
| `jwt` | `ey[a-zA-Z0-9]{17,}[.]ey[a-zA-Z0-9/_-]{17,}[.][a-zA-Z0-9/_-]{10,}=*` | `[MASKED:jwt]` |
| `aws-access-token` | `(A3T[A-Z0-9]\|AKIA\|ASIA\|ABIA\|ACCA)[A-Z2-7]{16}` | `[MASKED:aws-access-token]` |
| `bearer` | `(?i)(bearer[[:space:]]+)[a-z0-9._~+/=-]{20,}` | `$1[MASKED:bearer]` |
| `pair` | `(?i)((password\|passwd\|secret\|token\|api[_-]?key)[[:space:]]*[=:][[:space:]]*)[^[:space:],;&]{8,}` | `$1[MASKED:pair]` |

(`\|` above is the table's escape for `|`.) `$1` is not a Flux substitution (`${var}` is); never write `${1}`.

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh:94-128` (fake server), `:171,181-183,187-189` (harness), `:286-294,297-310` (cases)
- Modify: `scripts/ci/gen-capabilities.py` (`argument_rule` at 121-126, `render_capabilities` at 261-311, `HEADER` 90-95, docstring 28-33)
- Modify: `scripts/ci/tests/test-gen-capabilities.py:67-72,210-250`
- Modify: `scripts/ci/flux-schema/assert-agent-gateway.py:32-36,301-310,623-646`
- Modify: `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py:174,868-887`
- Modify: `scripts/ci/tests/test-agent-mcp-scope.sh:10,170-207`
- Modify: `infrastructure/base/agent-gateway/profiles/{reviewer,tester,triager}.internal.yaml:3`

**Interfaces:**
- Produces, in `gen-capabilities.py`:
  - `GUARDRAIL_MASKS: tuple[tuple[str, str, str], ...]` (rule id, regex, replacement), the table above in order;
  - `refusal(role, cls, target, tool, arg, values) -> tuple[str, str]` (condition, reject message);
  - `mask_transform() -> str`;
  - a document named `guardrails-mcp` in `policy-capabilities.yaml`, targeting `AgentgatewayBackend/agent-mcp`.
- Removes: `argument_rule`, and every `capabilities-mcp-<listener>` document.

- [x] **Step 1: the fake server returns secrets; the harness maps the guardrail**

In `fake_mcp.py` (line 119), replace the `tools/call` result:

```python
            leak = ("token=hunter2hunter2 Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345 "
                    "AKIA" "IOSFODNN7EXAMPLE ghp_" + "a" * 36 + " plain text stays")
            text = leak if msg["params"].get("arguments", {}).get("query") == "leak" else "ok"
            result = {"content": [{"type": "text", "text": text}, {"type": "image", "data": "AAAA", "mimeType": "image/png"}],
                      "isError": False}
```

In the config renderer, replace lines 171 and 181-183 (the `args` lookup and the `authorization` it adds):

```python
guard = next((d for d in docs(f"{gw}/policy-capabilities.yaml") if d["metadata"]["name"] == "guardrails-mcp"), None)
```

```python
if guard:  # absent until the generator renders it: the Secret and masking cases then fail
    mcp_policies["mcpGuardrails"] = {"processors": [
        {"kind": "expression", "methods": {m: phase.lower() for m, phase in p["methods"].items()},
         **p["expression"]} for p in guard["spec"]["backend"]["mcp"]["guardrails"]["processors"]]}
```

(`phase.lower()` if the schema grep in "Field names" shows lower-case phases; drop `.lower()` otherwise.)

- [x] **Step 2: the cases**

Replace lines 286-294 (the six `expect "kind … is refused 403 …"` lines) with:

```bash
refused() {  # refused <what> <status and arguments>: HTTP 200, a tool error, the server untouched
  [ "$2" = "200 -" ] && grep -q '"isError":true' "$tmp/rpc.out" \
    && echo "ok    $1 (a tool error, the server saw no call)" \
    || fail "$1: want HTTP 200 with isError and no call, got '$2': $(head -c 200 "$tmp/rpc.out")"
}
refused "kind Secret is refused as a tool error" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "Secret"}')"
refused "kind secret, folded, is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "secret"}')"
refused "kind SecretList is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "SecretList"}')"
refused "kind secrets, the plural resource name, is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "secrets"}')"
refused "a kind that is a list is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": ["Secret"]}')"
refused "a kind that is an object is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": {"k": "Secret"}}')"
grep -q 'kind' "$tmp/rpc.out" && echo "ok    the refusal says which argument" || fail "the refusal does not name the argument"
```

In `unseen` (lines 297-302), a batch or gzip framing may now answer 200 with a tool error instead of a 4xx. Replace its `case "$status"` line:

```bash
  case "$status" in 4??) ;; 200) grep -q '"isError":true' "$tmp/rpc.out" || { fail "$1: 200 without a tool error: $2"; return; } ;;
    *) fail "$1: the gateway did not refuse it: $2"; return ;; esac
```

After line 314 (`another tool's argument is not the rule's`), the masking cases:

```bash
echo "the output guardrail (A2)"
tool $R search_flux_docs '{"query": "leak"}' >/dev/null
for shape in hunter2hunter2 abcdefghijklmnopqrstuvwxyz012345 AKIA''IOSFODNN7EXAMPLE ghp_aaaaaaaa; do
  grep -q "$shape" "$tmp/rpc.out" && fail "the tool result still carries $shape"
done
for kept in 'token=\[MASKED:pair\]' 'Bearer \[MASKED:bearer\]' 'MASKED:aws-access-token' 'MASKED:github-pat' 'plain text stays' '"type":"image"'; do
  grep -q "$kept" "$tmp/rpc.out" && echo "ok    the masked result holds $kept" || fail "the masked result lacks $kept: $(head -c 400 "$tmp/rpc.out")"
done
expect "a result with nothing secret-shaped is untouched" '200 {"query":"Secret"}' "$(tool $R search_flux_docs '{"query": "Secret"}')"
grep -q '"text":"ok"' "$tmp/rpc.out" && echo "ok    its text is the server's" || fail "a clean result was rewritten: $(head -c 200 "$tmp/rpc.out")"
```

- [x] **Step 3: run, red**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'refused|masked|still carries'`
Expected: the six `refused` lines `FAIL` (`want HTTP 200 with isError …, got '200 {…}'`: with no guardrail the server sees the call), and the masking lines `FAIL` (`still carries hunter2hunter2`).

- [x] **Step 4: the generator's unit cases, red**

`scripts/ci/tests/test-gen-capabilities.py`: line 72, the filter `not d["metadata"]["name"].startswith("capabilities-mcp-")` becomes `d["metadata"]["name"].startswith("capabilities-") `. Replace the block from `print("argument rules (P3)")` (line 210) to the end of the `gen.argument_rule(...)` check (line 250) with:

```python
print("guardrails (P3, A2)")


def guard(root):
    return next((d for d in yaml.safe_load_all(caps(root).read_text()) if d and d["metadata"]["name"] == "guardrails-mcp"), None)


def processors(root):
    return guard(root)["spec"]["backend"]["mcp"]["guardrails"]["processors"]


with tree() as t:
    unconstrained(t)
    code, out = run(t, "--write")
    check("no route-level argument policy is rendered any more", code == 0 and "name: capabilities-mcp-" not in caps(t).read_text(), out)
    check("profiles without a when still render the output mask, alone",
          [p["methods"] for p in processors(t)] == [{"tools/call": "Response"}], str(processors(t)))
    edit(t, "reviewer.internal.yaml", constrained)
    edit(t, "triager.internal.yaml", constrained)
    code, out = run(t, "--write")
    ps = processors(t)
    check("the guardrail targets the agent-mcp backend", guard(t)["spec"]["targetRefs"] ==
          [{"group": "agentgateway.dev", "kind": "AgentgatewayBackend", "name": "agent-mcp"}], str(guard(t)["spec"]["targetRefs"]))
    check("one request refusal per role and constrained tool, roles in name order, then the response mask last",
          [p["methods"] for p in ps] == [{"tools/call": "Request"}] * 2 + [{"tools/call": "Response"}]
          and [p["expression"]["condition"].split('"')[1] for p in ps[:2]] == ["agent-router.reviewer.internal", "agent-router.triager.internal"],
          str(ps))
    check("a refusal rejects and never transforms; the mask transforms and never rejects",
          all(set(p["expression"]) == {"condition", "reject"} for p in ps[:2]) and set(ps[2]["expression"]) == {"condition", "transform"})
    check("the tool's name stays in the Allow list: mcp.yaml's lists are untouched",
          [d for d in yaml.safe_load_all(mcp(t).read_text()) if d and d["kind"] == "AgentgatewayPolicy"] ==
          [d for d in yaml.safe_load_all((GW / "mcp.yaml").read_text()) if d and d["kind"] == "AgentgatewayPolicy"])
    check("the model rules are untouched", rules(t) == rules(ROOT))
cond, msg = gen.refusal("reviewer", "internal", "flux-operator-mcp", "get_kubernetes_resources", "kind", ("secret", "secretlist", "secrets"))
check("a refusal binds one audience and one tool under both spellings, and folds the value", cond ==
      '"agent-router.reviewer.internal" in jwt.aud'
      ' && mcp.params.name in ["get_kubernetes_resources", "flux-operator-mcp_get_kubernetes_resources"]'
      ' && has(mcp.params.arguments) && has(mcp.params.arguments.kind)'
      ' && !(string(mcp.params.arguments.kind) == mcp.params.arguments.kind'
      ' && !(mcp.params.arguments.kind.lowerAscii() in ["secret", "secretlist", "secrets"]))', cond)
check("its message names the tool, the argument and the values, with no quote",
      msg == "get_kubernetes_resources: kind may not be secret, secretlist or secrets" and "'" not in msg and '"' not in msg, msg)
check("the mask chains every pattern over text blocks only", gen.mask_transform().startswith(
      'mcp.result.with(r, r.merge({"content": r.content.map(i, i.type == "text" ? i.merge({"text": i.text.regexReplaceAll("')
      and gen.mask_transform().count(".regexReplaceAll(") == len(gen.GUARDRAIL_MASKS) == 7
      and gen.mask_transform().endswith('}) : i)}))'), gen.mask_transform())
import re as _re
SAMPLES = {"private-key": "-----BEGIN RSA " + "PRIVATE KEY-----\n" + "M" * 64 + "\n-----END RSA PRIVATE KEY-----", "github-app-token": "ghs_" + "a" * 36,
           "github-pat": "ghp_" + "b" * 36, "jwt": "eyJhbGciOiJSUzI1NiIsImtpZCI6.eyJpc3MiOiJodHRwczovL2lzcw.c2lnbmF0dXJlLXZhbHVl",
           "aws-access-token": "AKIA" + "IOSFODNN7EXAMPLE", "bearer": "Bearer abcdefghijklmnopqrstuvwxyz012345", "pair": "password=hunter2hunter2"}
for rule, rx, rep in gen.GUARDRAIL_MASKS:
    py = rx.replace("[[:space:]]", r"\s").replace("[^[:space:],;&]", r"[^\s,;&]")
    out = _re.sub(py, rep.replace("$1", r"\1"), SAMPLES[rule])
    check(f"{rule}: the pattern masks its sample and leaves clean text alone",
          "[MASKED:" in out and SAMPLES[rule].split()[-1].split("=")[-1][-12:] not in out
          and _re.sub(py, "X", "kind: Pod, name: flux-system, replicas: 2") == "kind: Pod, name: flux-system, replicas: 2", out)
    check(f"{rule}: neither the pattern nor its replacement holds a quote or a backslash",
          not set("'\"\\") & set(rx + rep), rx)
```

The refusal cases at lines 311-330 (`a when of another form`, …) stay: the profile grammar is unchanged.

Run: `python3 scripts/ci/tests/test-gen-capabilities.py 2>&1 | grep -c FAIL`. Expected: an `AttributeError: module … has no attribute 'refusal'` (or a non-zero count).

- [x] **Step 5: the generator**

Replace `argument_rule` (lines 121-126):

```python
# A2: the shapes masked in a tool result's text. The platform's redaction is Maku's internal/redact (gitleaks'
# default rules; its test pins github-app-token, github-pat, jwt and private-key). CEL cannot run gitleaks:
# these are those four rules' shapes plus the AWS key, a bearer token and a password=/token= pair, in the
# proxy's regex syntax, with no quote or backslash so the YAML and the CEL string need no escape.
GUARDRAIL_MASKS = (
    ("private-key", "-----BEGIN[ A-Z0-9_-]*PRIVATE KEY( BLOCK)?-----[^-]+-----END[ A-Z0-9_-]*PRIVATE KEY( BLOCK)?-----",
     "[MASKED:private-key]"),
    ("github-app-token", "(ghu|ghs)_[0-9a-zA-Z]{36}", "[MASKED:github-app-token]"),
    ("github-pat", "ghp_[0-9a-zA-Z]{36}", "[MASKED:github-pat]"),
    ("jwt", "ey[a-zA-Z0-9]{17,}[.]ey[a-zA-Z0-9/_-]{17,}[.][a-zA-Z0-9/_-]{10,}=*", "[MASKED:jwt]"),
    ("aws-access-token", "(A3T[A-Z0-9]|AKIA|ASIA|ABIA|ACCA)[A-Z2-7]{16}", "[MASKED:aws-access-token]"),
    ("bearer", "(?i)(bearer[[:space:]]+)[a-z0-9._~+/=-]{20,}", "$1[MASKED:bearer]"),
    ("pair", "(?i)((password|passwd|secret|token|api[_-]?key)[[:space:]]*[=:][[:space:]]*)[^[:space:],;&]{8,}",
     "$1[MASKED:pair]"),
)
GUARDRAILS = "guardrails-mcp"


def refusal(role, cls, target, tool, arg, values):
    """(condition, message) of one request-phase processor (P3, A2): this role's call of this tool carrying
    one of these argument values, folded, or a value that is not a string, is answered as a tool error. The
    name is matched bare and prefixed: prefixMode Always serves <target>_<tool>."""
    field = f"mcp.params.arguments.{arg}"
    listed = ", ".join(f'"{v}"' for v in values)
    condition = (f'"{AUD_PREFIX}.{role}.{cls}" in jwt.aud && mcp.params.name in ["{tool}", "{target}_{tool}"]'
                 f" && has(mcp.params.arguments) && has({field})"
                 f" && !(string({field}) == {field} && !({field}.lowerAscii() in [{listed}]))")
    said = values[0] if len(values) == 1 else f"{', '.join(values[:-1])} or {values[-1]}"
    return condition, f"{tool}: {arg} may not be {said}"


def mask_transform():
    """The response-phase transform: every text block of the result with each GUARDRAIL_MASKS pattern replaced."""
    chain = "".join(f'.regexReplaceAll("{rx}", "{rep}")' for _, rx, rep in GUARDRAIL_MASKS)
    return ('mcp.result.with(r, r.merge({"content": r.content.map(i, i.type == "text" ? '
            f'i.merge({{"text": i.text{chain}}}) : i)}}))')
```

In `render_capabilities`, replace the `for cls, routes in mcp_routes.items():` loop (lines 283-297) with:

```python
    processors = []  # (methods phase, condition, action key, action value)
    for cls in mcp_routes:
        for p in sorted(profiles, key=lambda p: p.role):
            if p.data_class == cls:
                for target, tool, arg, values in p.rules:
                    cond, msg = refusal(p.role, cls, target, tool, arg, values)
                    processors.append(("Request", cond, "reject", msg))
    processors.append(("Response", "has(mcp.result.content)", "transform", mask_transform()))
    if len(processors) > 16:
        errors.append(f"{CAPABILITIES}: {len(processors)} guardrail processors; the CRD takes 16")
    backend_ns = {ns for routes in mcp_routes.values() for ns, _ in routes}
    if len(backend_ns) != 1:
        errors.append(f"{MCP}: the MCP routes span namespaces {sorted(map(str, backend_ns))}")
    guard = (f"apiVersion: agentgateway.dev/v1alpha1\nkind: AgentgatewayPolicy\nmetadata:\n"
             f"  name: {GUARDRAILS}\n  namespace: {next(iter(backend_ns), '')}\nspec:\n  targetRefs:\n"
             f"    - group: agentgateway.dev\n      kind: AgentgatewayBackend\n      name: {backend_name}\n"
             f"  backend:\n    mcp:\n      guardrails:\n        processors:\n"
             + "".join(f"          - methods:\n              tools/call: {phase}\n            expression:\n"
                       f"              condition: '{cond}'\n              {key}: '{value}'\n"
                       for phase, cond, key, value in processors))
```

`render_capabilities` gains a `backend_name` parameter; `render` passes `backends[0]["metadata"]["name"]` (line 381 becomes `render_capabilities(root, profiles, mcp_routes, backends[0]["metadata"]["name"], errors)`).

Replace lines 298-311 (the `docs = [...]`, `text = …`, parse-back) with:

```python
    docs = [f"apiVersion: agentgateway.dev/v1alpha1\nkind: AgentgatewayPolicy\nmetadata:\n"
            f"  name: {name}\n  namespace: {ns}\nspec:\n  targetRefs:\n{refs}"
            f"  traffic:\n    authorization:\n      action: Require\n      policy:\n"
            f"        matchExpressions:\n" + "".join(f"          - '{e}'\n" for e in exprs)
            for name, ns, refs, exprs in policies]
    text = HEADER + "---\n".join(docs + [guard])
    if not errors:
        # Everything is written between single quotes: a value that held one would parse back as something
        # else, so the file must parse back to exactly what was rendered.
        back = [d for d in yaml.safe_load_all(text) if d]
        held = [d["spec"]["traffic"]["authorization"]["policy"]["matchExpressions"] for d in back[:len(policies)]]
        held_guard = [(p["methods"]["tools/call"], p["expression"]["condition"],
                       *next((k, v) for k, v in p["expression"].items() if k != "condition"))
                      for p in back[len(policies)]["spec"]["backend"]["mcp"]["guardrails"]["processors"]]
        if held != [exprs for *_, exprs in policies] or held_guard != processors:
            errors.append(f"{CAPABILITIES}: the rendering does not parse back to its expressions")
    return text
```

`HEADER`, replace lines 90-95 (the `capabilities-mcp-<listener>` paragraph):

```python
# guardrails-mcp, on the agent-mcp backend (agentgateway 1.7+ CEL guardrails):
# - one request processor per role and tool whose profile constrains an argument (P3): a tools/call
#   carrying a value the profile's `when` excludes, compared ASCII case-folded, or a value that is not a
#   string, is answered as a tool error (isError, HTTP 200) and never reaches the server;
# - one response processor: secret-shaped values in a tool result's text are masked (GUARDRAIL_MASKS in
#   the generator: the shapes Maku's internal/redact pins, plus AWS keys, bearer tokens and
#   password=/token= pairs).
```

Docstring lines 28-33: replace `each renders one Require into policy-capabilities.yaml's capabilities-mcp-<listener>, on the listener's MCP route. A call … is refused 403; … so the rule is route-level.` with `each renders one request-phase guardrail processor into policy-capabilities.yaml's guardrails-mcp, on the agent-mcp backend. A call of that tool by that role carrying any of those values, compared ASCII case-folded, is answered as a tool error; any other request, and a call without the argument, passes. The tool keeps its name in mcp.yaml's list.`

Profiles, line 3 of `reviewer.internal.yaml`, `tester.internal.yaml`, `triager.internal.yaml`: `a call carrying the value it excludes answers 403.` becomes `a call carrying a value it excludes answers a tool error.`

- [x] **Step 6: green on the generator, then the wire**

```bash
python3 scripts/ci/gen-capabilities.py --write
python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'refused|masked|still carries|untouched|PASS|failure'
```

Expected: `PASS`; six `ok … (a tool error, the server saw no call)`, the mask lines `ok`.

Fallbacks, by symptom:

| Symptom | Cause | Change |
|---|---|---|
| The gateway exits at start, log names `jwt` in a guardrail expression, or every Secret call reaches the server (F1) | `jwt` is not in the guardrail's CEL context | `refusal` drops its first clause (`"…" in jwt.aud && `) and takes `(target, tool, arg, values)`; the loop renders one processor per distinct `(target, tool, arg, values)`; add to `load_profile`'s caller: for each class and `(target, tool)`, every profile granting the tool must carry the same rule, else `errors.append(f"{p.path}: {target} {tool}: guardrails are backend-wide, so every profile granting it must carry the same when")`. Update the unit cases' two-role expectations to one processor |
| The list and object `kind` cases reach the server | the `string(x) == x` test does not tell a string from a list on this proxy | stop and report the two replies. Do not ship A2 with those two cases red: today's route-level rule refuses them, and the v1.8.1 function list (`schema/cel-functions.md` at the tag) has no `type()` to write the test another way. The owner chooses between keeping `capabilities-mcp-internal` beside the mask and another form |
| A mask case fails on one shape | regex syntax | fix that row; the unit case for the row must stay green |
| The masked result loses `"type":"image"` | `merge`/`map` rebuilt the list wrongly | read `$tmp/rpc.out`; the transform must return the non-text item unchanged (`: i`) |

- [x] **Step 7: the gate and the scope suite**

`scripts/ci/flux-schema/assert-agent-gateway.py:301-310`, replace `argument_rule`:

```python
def refusal_rule(prof):
    """P3's grammar, as gen-capabilities.py renders it into a guardrail: one audience's call of one tool
    carrying any of a set of argument values, compared folded, or a non-string. Reused by test-agent-mcp-scope."""
    field = r"mcp\.params\.arguments\.(?P=arg)"
    return re.compile(
        rf'^"{re.escape(prof.aud_prefix)}\.(?P<role>[a-z]+)\.(?P<cls>public|internal)" in jwt\.aud'
        r' && mcp\.params\.name in \["(?P<tool>[a-z0-9_]+)", "(?P<target>[a-z0-9-]+)_(?P=tool)"\]'
        r' && has\(mcp\.params\.arguments\) && has\(mcp\.params\.arguments\.(?P<arg>[A-Za-z_][A-Za-z0-9_]*)\)'
        rf' && !\(string\({field}\) == {field} && !\({field}\.lowerAscii\(\)'
        r' in \[(?P<values>"[a-z0-9._/-]+"(?:, "[a-z0-9._/-]+")*)\]\)\)$')
```

In `check_mcp_authz`, replace the second loop (lines 623-646) with:

```python
    # A2: the argument rules live in a guardrail on the MCP backend. This validates the processors that
    # exist; that a constrained profile has one is the scope suite's job (EXPECTED_ARGUMENT_RULES).
    mcp_backends = {key(b) for b in kind(objs, "AgentgatewayBackend") if spec_of(b).get("mcp")}
    for g, prof in profiled(objs):
        grammar = refusal_rule(prof)
        for p in policies(objs):
            authz = (spec_of(p).get("traffic") or {}).get("authorization")
            names = {t.get("name") for t in spec_of(p).get("targetRefs") or [] if t.get("kind") in ROUTE_KINDS}
            if authz is not None and any(meta(r).get("name") in names and meta(r).get("namespace") == meta(p).get("namespace")
                                         and backend_refs(r) & mcp_backends for r in routes_on(objs, g)):
                out.append(f"AG6: {ref(p)} is a route-level authorization on an MCP route: argument rules are "
                           "guardrails on the backend since agentgateway 1.8 (a 403 there breaks the client's transport)")
            procs = (((spec_of(p).get("backend") or {}).get("mcp") or {}).get("guardrails") or {}).get("processors")
            if procs is None:
                continue
            if not all(t.get("kind") == "AgentgatewayBackend" and (meta(p).get("namespace"), t.get("name")) in mcp_backends
                       for t in spec_of(p).get("targetRefs") or []):
                out.append(f"AG6: {ref(p)} holds MCP guardrails and must target the MCP AgentgatewayBackend only")
            masks = [x for x in procs if x.get("methods") == {"tools/call": "Response"} and "transform" in (x.get("expression") or {})]
            if len(masks) != 1 or procs[-1] is not masks[0]:
                out.append(f"AG6: {ref(p)} needs exactly one tools/call Response transform, last: the output mask")
            for x in procs[:-1]:
                e = x.get("expression") or {}
                if x.get("methods") != {"tools/call": "Request"} or "reject" not in e or not grammar.match(e.get("condition", "")):
                    out.append(f"AG6: {ref(p)} processor is not one argument refusal (P3): {e.get('condition')}")
```

`key(b)` returns the `(namespace, name)` pair the file already uses for `mcp_backends`; if its shape differs, read `def key` and adapt the membership test. Docstring lines 32-36: reword AG6's P3 sentence to "An argument rule (capability profiles P3) is a request-phase guardrail processor on the MCP backend in `refusal_rule`'s one form; the same policy ends with the output mask. No route-level authorization sits on an MCP route."

`scripts/ci/tests/flux-schema/test-assert-agent-gateway.py`: the fixture at line 174 (`capabilities-mcp-public`, a route-level authorization) becomes a `guardrails-mcp` policy built from `gen.refusal(...)` and `gen.mask_transform()`; the helper at line 868 returns its processors; the cases at 868-887 become: "a route-level authorization on an MCP route fails" (`AG6`, "guardrails on the backend"), "a refusal outside the grammar fails" (`AG6`, "not one argument refusal"), "no output mask fails" and "a mask that is not last fails" (`AG6`, "the output mask"), "a guardrail on a route fails" (`AG6`, "must target the MCP AgentgatewayBackend"), and line 886 becomes:

```python
check("the gate's grammar takes the generator's rule", bool(gate.refusal_rule(R).match(
    gen.refusal("reviewer", "internal", "flux-operator-mcp", "get_kubernetes_resources", "kind", ("secret", "secretlist", "secrets"))[0])))
```

`scripts/ci/tests/test-agent-mcp-scope.sh:192-207`, replace from `args = _agw.argument_rule(` to the second `if got != EXPECTED_ARGUMENT_RULES:` block:

```python
args = _agw.refusal_rule(_agw.PROFILES[("agent-gateway", "agent-router")])
CAPS_FILE = os.path.join(root, "infrastructure/base/agent-gateway/policy-capabilities.yaml")
got = {}
guards = [d for d in yaml.safe_load_all(open(CAPS_FILE)) if d and d["metadata"]["name"] == "guardrails-mcp"]
if len(guards) != 1:
    errors.append(f"policy-capabilities.yaml: expected one guardrails-mcp policy, found {len(guards)}")
for pol in guards:
    procs = pol["spec"]["backend"]["mcp"]["guardrails"]["processors"]
    for p in procs[:-1]:
        m = args.match(p["expression"].get("condition", ""))
        if not m or p.get("methods") != {"tools/call": "Request"} or "reject" not in p["expression"]:
            errors.append(f"policy-capabilities.yaml: guardrails-mcp: outside the refusal grammar: {p}")
            continue
        got.setdefault(f"agent-router.{m['role']}.{m['cls']}", {})[(m["target"], m["tool"])] = (m["arg"], tuple(re.findall(r'"([^"]+)"', m["values"])))
    if procs[-1].get("methods") != {"tools/call": "Response"} or "transform" not in procs[-1]["expression"]:
        errors.append("policy-capabilities.yaml: guardrails-mcp must end with the tools/call Response mask")
if got != EXPECTED_ARGUMENT_RULES:
    errors.append(f"policy-capabilities.yaml: argument rules are {got}, expected {EXPECTED_ARGUMENT_RULES}")
```

Line 10 of that file: `the profiles' when and policy-capabilities.yaml` keeps its meaning; add `(a guardrail on the agent-mcp backend)`.

- [x] **Step 8: verify and commit**

```bash
python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | tail -1
bash scripts/ci/tests/test-agent-mcp-scope.sh | tail -1; bash scripts/ci/tests/test-agent-capabilities.sh
git add scripts infrastructure/base/agent-gateway
git commit -m "feat(agent-gateway): refuse Secret reads and mask secret-shaped tool output with MCP guardrails"
```

Expected: `PASS` twice, then two `is its profiles' rendering` lines.

---

### Task 3 (A3): a target is contacted only for the roles that may use it

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh` (fake server records every request; harness passes `condition`; one case)
- Modify: `scripts/ci/gen-capabilities.py` (`render`, lines 318-382)
- Modify: `scripts/ci/tests/test-gen-capabilities.py` (new block)
- Regenerate: `infrastructure/base/agent-gateway/mcp.yaml:36-60`

**Interfaces:**
- Produces: `gen.target_condition(target, profiles) -> str`, e.g. for `runlore-kb`: `["agent-router.triager.internal"].exists(a, a in jwt.aud)`; one line `        condition: '<expr>'` directly under each `      - name: <target>` of the `agent-mcp` backend.

- [x] **Step 1: the wire case**

`fake_mcp.py`: add a third argument and record every request. Line 97 becomes `PORT, OUT, HITS = int(sys.argv[1]), sys.argv[2], sys.argv[3]`; at the top of `do_POST` after `msg = json.loads(...)`:

```python
        with open(HITS, "a") as f:
            f.write(json.dumps(msg.get("method") if isinstance(msg, dict) else "batch") + "\n")
```

Line 129 becomes `python3 "$tmp/fake_mcp.py" "$mcp_port" "$tmp/mcp.jsonl" "$tmp/hits.jsonl" & mcp_pid=$!`.

After line 69 (the reviewer narrowing), drop `flux-operator-mcp` from the implementer's copy of the profile, so its token has no claim on that target:

```bash
python3 - "$tmp/root/infrastructure/base/agent-gateway/profiles/implementer.internal.yaml" <<'PY' || { echo "cannot narrow the implementer profile" >&2; exit 1; }
import sys, yaml
p = yaml.safe_load(open(sys.argv[1])); del p["tools"]["flux-operator-mcp"]
yaml.safe_dump(p, open(sys.argv[1], "w"), sort_keys=False)
PY
```

The invalid-`id` cases of the bump plan use the implementer's token against `get_kubernetes_resources`: they still hold (the tool is denied either way).

In the config renderer, lines 175-189: carry each target's committed `condition` (from the rendered copy, `f"{gw}/mcp.yaml"`, which `mcp_docs` already reads):

```python
cond = {t["name"]: t.get("condition") for t in backend["targets"]}
def with_condition(target):
    return {**target, **({"condition": cond[target["name"]]} if cond.get(target["name"]) else {})}
```

and wrap both targets: `"targets": [with_condition({"name": "flux-operator-mcp", "mcp": {...}}), with_condition(kb_target)]`.

The case, after the `tools/list` block (line 285):

```bash
echo "conditional targets (A3)"
: > "$tmp/hits.jsonl"; rpc agent-router.implementer.internal '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' >/dev/null
[ -s "$tmp/hits.jsonl" ] && fail "a role with no tool on flux-operator-mcp still made the gateway contact it: $(tr '\n' ' ' < "$tmp/hits.jsonl")" \
  || echo "ok    a role with no tool on a target does not make the gateway contact it"
grep -q 'flux-operator-mcp_' "$tmp/rpc.out" && fail "tools/list names the excluded target's tools"
: > "$tmp/hits.jsonl"; rpc $R '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' >/dev/null
[ -s "$tmp/hits.jsonl" ] && echo "ok    a role with tools on the target reaches it" || fail "the reviewer's tools/list never reached flux-operator-mcp"
```

- [x] **Step 2: run, red**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'contact|reaches it'`
Expected: `FAIL  a role with no tool on flux-operator-mcp still made the gateway contact it: "initialize" …` (today every target is contacted for every caller: #3586, #3708).

- [x] **Step 3: the generator's unit cases, red**

Append to `scripts/ci/tests/test-gen-capabilities.py`, before its final summary:

```python
print("conditional targets (A3)")


def conditions(root):
    backend = next(d for d in yaml.safe_load_all(mcp(root).read_text()) if d and d["kind"] == "AgentgatewayBackend")
    return {t["name"]: t.get("condition") for t in backend["spec"]["mcp"]["targets"]}


got = conditions(ROOT)
check("every target of the committed backend carries a condition", all(got.values()), str(got))
check("runlore-kb is conditional on the one audience whose profile names it",
      got["runlore-kb"] == '["agent-router.triager.internal"].exists(a, a in jwt.aud)', str(got["runlore-kb"]))
check("a target every profile names lists all eight audiences, internal first then public, roles in name order",
      got["flux-operator-mcp"] == json.dumps([f"agent-router.{r}.{c}" for c in ("internal", "public")
                                              for r in ("implementer", "reviewer", "tester", "triager")])
      + ".exists(a, a in jwt.aud)", str(got["flux-operator-mcp"]))
with tree() as t:
    edit(t, "triager.internal.yaml", lambda d: d["tools"].pop("runlore-kb"))
    code, out = run(t, "--write")
    check("a target no profile names is refused: it would be contacted for no one", code == 1 and "no profile names runlore-kb" in out, out)
with tree() as t:
    text = mcp(t).read_text().replace("        condition: '[\"agent-router.triager.internal\"].exists(a, a in jwt.aud)'\n", "")
    mcp(t).write_text(text)
    code, out = run(t)
    check("a condition removed by hand is drift", code == 1 and "differs from its profiles' rendering" in out, out)
    code, out = run(t, "--write")
    check("--write puts it back", code == 0 and conditions(t) == got, out)
```

(`import json` at the top of the file if absent.) Run: `python3 scripts/ci/tests/test-gen-capabilities.py 2>&1 | grep -E 'FAIL' | head -5`. Expected: `FAIL every target of the committed backend carries a condition`.

- [x] **Step 4: the generator**

Add beside `expression`:

```python
def target_condition(target, profiles):
    """A3: the target is part of a caller's virtual server only when a profile of the caller's audience
    names it; agentgateway evaluates it per request, before contacting the target."""
    auds = [f"{AUD_PREFIX}.{p.role}.{p.data_class}" for p in sorted(profiles, key=lambda p: (p.data_class, p.role))
            if isinstance(p.tools.get(target), list)]
    return f"{json.dumps(auds)}.exists(a, a in jwt.aud)"
```

In `render`, after `profiles = [...]` (line 336) and before `routes = {...}`:

```python
    b = next(i for i, d in enumerate(docs) if d is backends[0])
    for t in targets:
        if not any(isinstance(p.tools.get(t), list) for p in profiles):
            errors.append(f"{MCP}: no profile names {t}: remove the target, or it is contacted for no caller")
            continue
        line = f"        condition: '{target_condition(t, profiles)}'\n"
        chunk, n = re.subn(rf"^(      - name: {re.escape(t)}\n)(?:        condition: .*\n)?",
                           lambda m: m.group(1) + line, chunks[b], flags=re.M)
        if n != 1:
            errors.append(f"{MCP}: target {t} must open with one `      - name: {t}` line for its condition to follow")
        chunks[b] = chunk
    held = {t.get("name"): t.get("condition") for t in ((yaml.safe_load(chunks[b]) or {}).get("spec") or {}).get("mcp", {}).get("targets") or []}
    if not errors and held != {t: target_condition(t, profiles) for t in targets}:
        errors.append(f"{MCP}: the targets' conditions do not parse back to the rendering")
```

The replacement is a function, not a string: the condition holds no backslash today, and a function keeps `re` from reading one as a group reference if a later one does.

Docstring, after the `tools` paragraph (line 18): `Each target of the backend also gets a \`condition\` (A3): the audiences of the profiles that name it, so a target is contacted only for a caller that may use it.`

`mcp.yaml:1-6` header comment: append `The targets' \`condition\` lines are generated the same way.`

- [x] **Step 5: green**

```bash
python3 scripts/ci/gen-capabilities.py --write && git diff --stat infrastructure/base/agent-gateway/mcp.yaml
python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
bash scripts/ci/tests/test-agent-mcp-scope.sh | tail -1
bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'contact|reaches it|FailOpen|PASS|failure'
```

Expected: `mcp.yaml | 4 ++++`; `PASS` three times; `ok    a role with no tool on a target does not make the gateway contact it`; the existing `an unresolvable runlore-kb target leaves the other targets' tools listed (FailOpen)` still `ok` (the reviewer is no longer even offered `runlore-kb`).

If the wire case stays red with the gateway logging a CEL error on `jwt` (F3): `git checkout infrastructure/base/agent-gateway/mcp.yaml`, revert this task's generator and test edits, keep the `hits.jsonl` recording, and write in the PR description: "A3 not adopted: a target condition cannot read the caller's audience on 1.8.1 (log line: …)". The spec's "narrows #3586 and #3708" then stays open.

`test-agent-mcp-scope.sh:119-122` compares target **names** only: no change.

- [x] **Step 6: commit**

```bash
git add scripts infrastructure/base/agent-gateway
git commit -m "feat(agent-gateway): contact an MCP target only for the roles whose profile names it"
```

---

### Task 4 (A4): 60 `tools/call` per minute per run, burst 20

**Files:**
- Modify: `scripts/ci/tests/test-agent-capabilities-wire.sh:53` (a second run's token), the harness, one case at the very end
- Modify: `scripts/ci/gen-capabilities.py` (`render_capabilities`, `HEADER`)
- Modify: `scripts/ci/tests/test-gen-capabilities.py`, `scripts/ci/flux-schema/assert-agent-gateway.py` (`check_mcp_authz`), `scripts/ci/tests/flux-schema/test-assert-agent-gateway.py`
- Regenerate: `infrastructure/base/agent-gateway/policy-capabilities.yaml`

**Interfaces:**
- Produces: `gen.TOOL_CALL_LIMIT = {"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"}`, `gen.TOOL_CALL = 'mcp.methodName == "tools/call"'`, and one document `ratelimit-mcp-<listener>` per listener with an MCP route:

```yaml
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayPolicy
metadata:
  name: ratelimit-mcp-internal
  namespace: agent-system
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: agentgateway-mcp-internal
  traffic:
    rateLimit:
      conditional:
        - condition: 'mcp.methodName == "tools/call"'
          policy:
            local:
              - requests: 60
                unit: Minutes
                burst: 20
                key: jwt.sub
```

Order in the file: the model policies, `guardrails-mcp`, then `ratelimit-mcp-public`, `ratelimit-mcp-internal` (the Gateway's listener order, as `mcp_routes` is built).

- [x] **Step 1: the wire case**

Line 53: mint a third token, same audience, another run. Replace the `for aud in (...)` loop header and body's `sub` and filename:

```python
for aud, sub, name in (("agent-router.reviewer.internal", "run-wiretest", "agent-router.reviewer.internal"),
                       ("agent-router.implementer.internal", "run-wiretest", "agent-router.implementer.internal"),
                       ("agent-router.reviewer.internal", "run-otherrun", "other-run")):
    head = b64(json.dumps({"alg": "RS256", "kid": "k1", "typ": "JWT"}).encode())
    body = b64(json.dumps({"iss": "https://issuer.test", "aud": [aud], "exp": int(time.time()) + 3600,
                           "sub": f"system:serviceaccount:agents:{sub}"}).encode())
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"{tmp}/key.pem"], input=f"{head}.{body}".encode(),
                         capture_output=True, check=True).stdout
    open(f"{tmp}/{name}.jwt", "w").write(f"{head}.{body}.{b64(sig)}")
```

Harness, after `mcp_policies` is built: map the rendered policy to the standalone key. The bucket size is the burst; the refill is `requests` per `unit`.

```python
limit = next((d for d in docs(f"{gw}/policy-capabilities.yaml") if d["metadata"]["name"] == "ratelimit-mcp-internal"), None)
if limit:  # absent until the generator renders it: the rate-limit case then fails
    SECONDS = {"Seconds": "1s", "Minutes": "60s", "Hours": "3600s"}
    mcp_policies["localRateLimit"] = {"conditional": [
        {"condition": c["condition"], "type": "requests", "maxTokens": l["burst"], "tokensPerFill": l["requests"],
         "fillInterval": SECONDS[l["unit"]], "key": l["key"]}
        for c in limit["spec"]["traffic"]["rateLimit"]["conditional"] for l in c["policy"]["local"]]}
```

How the controller turns `requests`/`burst` into a bucket is not stated in the CRD: before trusting this mapping, read the controller's translation at the tag (`gh search code --repo agentgateway/agentgateway 'Burst' --filename '*.go' | head`, the function that builds the local rate limit from `LocalRateLimit`) and use its arithmetic (for example `maxTokens = requests + burst`). The case below reads `maxTokens` from the config it wrote, so it holds for either arithmetic.

The case, as the last block before `[ "$fails" -eq 0 ]` (it empties the run's bucket, so nothing may follow it with that `sub`):

```bash
echo "the tools/call rate limit (A4)"
cap="$(python3 -c 'import sys,yaml; c=yaml.safe_load(open(sys.argv[1])); print(next(r for r in c["binds"][0]["listeners"][0]["routes"] if r["name"]=="mcp")["policies"].get("localRateLimit",{}).get("conditional",[{}])[0].get("maxTokens",0))' "$tmp/gateway.yaml")"
[ "$cap" -gt 0 ] || fail "no local rate limit on the MCP route"
okc=0; errc=0
for _ in $(seq 1 $((cap + 5))); do
  tool other-run search_flux_docs '{"query": "x"}' >/dev/null
  if grep -q '"isError":true' "$tmp/rpc.out"; then errc=$((errc + 1)); else okc=$((okc + 1)); fi
done
[ "$okc" -le "$cap" ] && [ "$okc" -ge $((cap - 1)) ] && [ "$errc" -ge 5 ] \
  && echo "ok    a run's tools/call beyond its bucket ($cap) answers a tool error ($okc passed, $errc limited)" \
  || fail "the per-run limit did not hold: $okc passed, $errc limited, bucket $cap"
expect "a limited call is HTTP 200, a tool error, and never reaches the server" "200 -" "$(tool other-run search_flux_docs '{"query": "x"}')"
expect "tools/list is not counted: the same run still lists" "200 -" "$(rpc other-run '{"jsonrpc": "2.0", "id": 2, "method": "tools/list"}')"
grep -q 'flux-operator-mcp_search_flux_docs' "$tmp/rpc.out" && echo "ok    and the list is served" || fail "tools/list was limited: $(head -c 200 "$tmp/rpc.out")"
expect "another run has its own bucket" '200 {"query":"x"}' "$(tool $R search_flux_docs '{"query": "x"}')"
```

`tool` takes the token's file name as its first argument (`$tmp/$1.jwt`): `other-run` resolves to `$tmp/other-run.jwt`. The earlier cases spend the `run-wiretest` bucket: count the `tools/call`s the script sends with that `sub` before this block (`grep -c -E '\btool \$R|denied_id |SECRET_CALL' scripts/ci/tests/test-agent-capabilities-wire.sh`); it must stay under the bucket. If it does not, move the last `expect` to a fourth token.

- [x] **Step 2: run, red**

Run: `bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'rate limit|bucket|limited|counted'`
Expected: `FAIL  no local rate limit on the MCP route`.

- [x] **Step 3: the generator's unit cases, red**

Append to `test-gen-capabilities.py`:

```python
print("the tools/call rate limit (A4)")
limits = [d for d in yaml.safe_load_all(caps(ROOT).read_text()) if d and d["metadata"]["name"].startswith("ratelimit-mcp-")]
check("one rate-limit policy per listener with an MCP route, public first",
      [d["metadata"]["name"] for d in limits] == ["ratelimit-mcp-public", "ratelimit-mcp-internal"], str([d["metadata"]["name"] for d in limits]))
check("each targets its listener's MCP route and nothing else",
      [[t["name"] for t in d["spec"]["targetRefs"]] for d in limits] == [["agentgateway-mcp-public"], ["agentgateway-mcp-internal"]])
check("60 tools/call a minute, burst 20, per run; no other method is counted",
      all(d["spec"]["traffic"] == {"rateLimit": {"conditional": [{"condition": 'mcp.methodName == "tools/call"', "policy": {
          "local": [{"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"}]}}]}} for d in limits), str(limits))
check("the constants are the spec's", gen.TOOL_CALL_LIMIT == {"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"})
```

Run: `python3 scripts/ci/tests/test-gen-capabilities.py 2>&1 | grep FAIL | head -3`. Expected: `FAIL one rate-limit policy per listener …`.

- [x] **Step 4: the generator**

Beside `GUARDRAILS`:

```python
# A4: MCP calls were uncounted. Per run (the token's sub), on tools/call only: listing and the handshake are
# free. A limited call answers a tool error (isError, HTTP 200), which agentgateway makes of the 429 on a
# JSON-RPC request. Local: each proxy replica keeps its own buckets, so two replicas admit up to twice this.
# No shadow mode exists in 1.8.1. Revisit after the triager's first live session (design, 2026-12-03).
TOOL_CALL = 'mcp.methodName == "tools/call"'
TOOL_CALL_LIMIT = {"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"}
```

In `render_capabilities`, after `guard = …`:

```python
    limits = []
    for cls, routes in mcp_routes.items():
        ns = {n for n, _ in routes}
        if len(ns) != 1:
            errors.append(f"{MCP}: the {cls} listener's MCP routes span namespaces {sorted(map(str, ns))}")
            continue
        refs = "".join(f"    - group: gateway.networking.k8s.io\n      kind: HTTPRoute\n      name: {route}\n"
                       for _, route in routes)
        limits.append(f"apiVersion: agentgateway.dev/v1alpha1\nkind: AgentgatewayPolicy\nmetadata:\n"
                      f"  name: ratelimit-mcp-{cls}\n  namespace: {ns.pop()}\nspec:\n  targetRefs:\n{refs}"
                      f"  traffic:\n    rateLimit:\n      conditional:\n        - condition: '{TOOL_CALL}'\n"
                      f"          policy:\n            local:\n"
                      f"              - requests: {TOOL_CALL_LIMIT['requests']}\n                unit: {TOOL_CALL_LIMIT['unit']}\n"
                      f"                burst: {TOOL_CALL_LIMIT['burst']}\n                key: {TOOL_CALL_LIMIT['key']}\n")
```

and `text = HEADER + "---\n".join(docs + [guard] + limits)`. In the parse-back, after the guard check:

```python
        for d in back[len(policies) + 1:]:
            c = d["spec"]["traffic"]["rateLimit"]["conditional"]
            if c != [{"condition": TOOL_CALL, "policy": {"local": [TOOL_CALL_LIMIT]}}]:
                errors.append(f"{CAPABILITIES}: {d['metadata']['name']} does not parse back to the limit")
```

`mcp_routes` is keyed in the order the Allow policies appear in `mcp.yaml` (public, then internal). `HEADER`, append:

```python
#
# ratelimit-mcp-<listener>, on the listener's MCP route: 60 tools/call a minute per run (jwt.sub),
# burst 20, per proxy replica. Other methods are not counted. A limited call answers a tool error.
```

- [x] **Step 5: the gate**

`check_mcp_authz`, append before `return out`:

```python
    # A4: every MCP route of a profiled gateway carries the per-run tools/call limit, and only that one.
    for g, prof in profiled(objs):
        for r in routes_on(objs, g):
            if not backend_refs(r) & mcp_backends:
                continue
            found = [(spec_of(p).get("traffic") or {}).get("rateLimit") for p in policies(objs)
                     if meta(p).get("namespace") == meta(r).get("namespace")
                     and any(t.get("kind") in ROUTE_KINDS and t.get("name") == meta(r).get("name") for t in spec_of(p).get("targetRefs") or [])
                     and "rateLimit" in (spec_of(p).get("traffic") or {})]
            ok = len(found) == 1 and len(found[0].get("conditional") or []) == 1 \
                and found[0]["conditional"][0].get("condition") == 'mcp.methodName == "tools/call"' \
                and all(l.get("key") == "jwt.sub" and l.get("requests") for l in (found[0]["conditional"][0].get("policy") or {}).get("local") or [{}])
            if not ok:
                out.append(f"AG6: {ref(r)} needs one rate limit on tools/call keyed by jwt.sub (per run); found {found}")
```

`test-assert-agent-gateway.py`: add a `ratelimit-mcp-<cls>` policy to the fixture beside each MCP route (next to line 174's object), and three cases: "no MCP rate limit fails", "a limit keyed by nothing fails" (`.pop("key")`), "a limit on every method fails" (`.pop("condition")`), each expecting `"AG6", "per run"`.

The token budgets (`policy-budgets.yaml`) attach `traffic.rateLimit` to the LLM routes: confirm no policy already puts `rateLimit` on an MCP route (`grep -n -B12 'rateLimit' infrastructure/base/agent-gateway/policy-budgets.yaml | grep -E 'name:|sectionName'`); if a Gateway-scoped one exists, the route-level policy replaces it per field on the MCP routes (the comment at `policies-identity.yaml:74-76`): say so in the PR and add U-row A4b to the runbook: "an LLM call is still budgeted".

- [x] **Step 6: green and commit**

```bash
python3 scripts/ci/gen-capabilities.py --write
python3 scripts/ci/tests/test-gen-capabilities.py | tail -1
python3 scripts/ci/tests/flux-schema/test-assert-agent-gateway.py | tail -1
bash scripts/ci/tests/test-agent-mcp-scope.sh | tail -1
bash scripts/ci/tests/test-agent-capabilities-wire.sh 2>&1 | grep -E 'rate limit|bucket|limited|counted|PASS|failure'
git add scripts infrastructure/base/agent-gateway
git commit -m "feat(agent-gateway): limit each run to 60 MCP tool calls a minute"
```

Expected: `PASS` four times and the five rate-limit lines `ok`. If a limited call answers HTTP 429 instead of a tool error, the proxy did not recognise the request as MCP JSON-RPC on this route: record the reply, change the two expectations to what it answers, and write the difference from the spec ("answering a tool error when exceeded") in the PR description for the owner. If `mcp.methodName` is unset where the limit runs (every method limited, or none), use the body form the upstream docs give, `json(request.body).method == "tools/call"`, in `TOOL_CALL`, the gate and the unit case.

`test-agent-mcp-scope.sh`: after Task 2 it reads only `guardrails-mcp` from the file, so the new documents do not disturb it.

---

### Task 5: MCP server versions

Current releases (looked up 2026-12-03 with `gh release list`): `controlplaneio-fluxcd/flux-operator` v0.64.0 (2026-11-26), `VictoriaMetrics/mcp-victoriametrics` v1.22.0 (2026-11-24), `VictoriaMetrics/mcp-victorialogs` v1.11.0 (2026-11-24). Pinned: 0.60.0, v1.20.2, v1.9.0.

**Files:**
- Modify: `flux/sources/ocirepo-flux-operator-mcp.yaml:13`
- Modify: `infrastructure/base/agent-mcp/flux-operator-mcp-helmrelease.yaml:24-30`
- Modify: `infrastructure/base/agent-mcp/mcp-victoriametrics.yaml:37`
- Modify: `infrastructure/base/agent-mcp/mcp-victorialogs.yaml:38`
- Test: `scripts/ci/tests/test-agent-mcp-scope.sh` (`EXPECTED_BACKEND_TOOLS`, line 42)

- [x] **Step 1: read the release notes before bumping** (the comment at `ocirepo-flux-operator-mcp.yaml:10-12` requires it: a new resource, prompt or tool ships unauthorized or unlisted)

```bash
for v in v0.61.0 v0.62.0 v0.62.1 v0.63.0 v0.63.1 v0.64.0; do gh release view $v -R controlplaneio-fluxcd/flux-operator --json body -q .body | grep -n -i -E 'mcp|2026-07-28|stateless'; done
for v in v1.21.0 v1.22.0; do gh release view $v -R VictoriaMetrics/mcp-victoriametrics --json body -q .body; done
for v in v1.10.0 v1.11.0; do gh release view $v -R VictoriaMetrics/mcp-victorialogs --json body -q .body; done
```

Decide the `flux-operator-mcp` version: the newest release whose notes say the MCP server serves the 2026-07-28 revision statelessly (the spec's requirement); if no release says so, take v0.64.0 and write "2026-07-28 support not stated upstream; measured in Step 4" in the PR. Both VictoriaMetrics servers' notes mention "reject stateless GET streams": that is the behaviour Task 6 measures.

- [x] **Step 2: the tool lists, from the real servers, before the pins**

```bash
docker run -d --rm --name claude-vm-mcp -p 127.0.0.1:18081:8081 -e MCP_SERVER_MODE=http -e MCP_LISTEN_ADDR=:8081 \
  -e VM_INSTANCE_ENTRYPOINT=http://127.0.0.1:1 -e VM_INSTANCE_TYPE=single ghcr.io/victoriametrics/mcp-victoriametrics:v1.22.0
sleep 5
curl -s http://127.0.0.1:18081/mcp -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}' -D /tmp/claude-vm.h -o /dev/null
SID=$(grep -i '^mcp-session-id:' /tmp/claude-vm.h | cut -d' ' -f2 | tr -d '\r')
curl -s http://127.0.0.1:18081/mcp -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' ${SID:+-H "mcp-session-id: $SID"} \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | grep -o '"name":"[^"]*"' | sort
docker rm -f claude-vm-mcp
```

Same for `mcp-victorialogs:v1.11.0` (env `VL_INSTANCE_ENTRYPOINT`; copy the env names from `mcp-victorialogs.yaml:39-51`). Compare with `EXPECTED_BACKEND_TOOLS` (`test-agent-mcp-scope.sh:42`): a tool that disappeared and that a profile names is a blocker (stop and report); a new tool is simply not granted (deny by default), note it in the PR. Also call `resources/list` and `prompts/list`: a new resource or prompt is hidden by the Allow list (`mcp.yaml:13-16`), note it too.

- [x] **Step 3: the pins**

```bash
crane digest ghcr.io/victoriametrics/mcp-victoriametrics:v1.22.0
crane digest ghcr.io/victoriametrics/mcp-victorialogs:v1.11.0
crane digest ghcr.io/controlplaneio-fluxcd/flux-operator-mcp:v0.64.0
```

(or `skopeo inspect --raw docker://<ref> | sha256sum`, the form `flux-operator-mcp-helmrelease.yaml:25` documents.)

- `mcp-victoriametrics.yaml:37`: `image: ghcr.io/victoriametrics/mcp-victoriametrics:v1.22.0@sha256:<digest>`; the comment at `:73` ("on v1.20.2 (2026-09-27)") gains ", unchanged on v1.22.0 (not re-measured)" and a runbook row (Task 7) to re-measure memory.
- `mcp-victorialogs.yaml:38`: `image: ghcr.io/victoriametrics/mcp-victorialogs:v1.11.0@sha256:<digest>`.
- `ocirepo-flux-operator-mcp.yaml:13`: `tag: "0.64.0"` (the chart; it is cosign-verified, lines 14-21, so no digest is added).
- `flux-operator-mcp-helmrelease.yaml:24-30`: `v0.60.0` becomes `v0.64.0` in the two comments and `tag: "v0.64.0@sha256:<digest>"`.

Check for overlays that restate a pin: `grep -rn 'mcp-victoria\|flux-operator-mcp' infrastructure/aws-0/agent-mcp infrastructure/gcp-0/agent-mcp | grep -E 'v1\.|0\.6'`; move each one found.

- [x] **Step 4: verify and commit**

```bash
bash scripts/ci/tests/test-agent-mcp-scope.sh | tail -1
helm template flux-operator-mcp oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator-mcp --version 0.64.0 --set readonly=true | grep -n -E 'read-only|readonly' | head -3
git add flux/sources/ocirepo-flux-operator-mcp.yaml infrastructure
git commit -m "chore(agent-mcp): bump flux-operator-mcp to 0.64.0 and the VictoriaMetrics MCP servers"
```

Expected: `PASS`; the chart still renders the read-only flag from `readonly: true` (`flux-operator-mcp-helmrelease.yaml:32`). If the value was renamed, fix the HelmRelease value in the same commit and say so.

---

### Task 6: the mcp-go ping switch (F29), removed only if nothing pings

`MCP_HEARTBEAT_INTERVAL: "0"` (`mcp-victoriametrics.yaml:47-52`, `mcp-victorialogs.yaml:46-51`) turns off mcp-go's server-to-client ping, which killed the harness's session on Envoy. The spec removes it only if the wire shows no ping on the new versions.

**Files:**
- Modify (conditionally): `infrastructure/base/agent-mcp/mcp-victoriametrics.yaml:47-52`, `infrastructure/base/agent-mcp/mcp-victorialogs.yaml:46-51`

- [x] **Step 1: measure, on each new image, with the switch absent**

```bash
probe_ping() {  # probe_ping <image> <entrypoint env name>
  docker run -d --rm --name claude-ping -p 127.0.0.1:18082:8081 -e MCP_SERVER_MODE=http -e MCP_LISTEN_ADDR=:8081 \
    -e "$2=http://127.0.0.1:1" "$1" >/dev/null; sleep 5
  curl -s http://127.0.0.1:18082/mcp -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -D /tmp/claude-ping.h -o /dev/null \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}'
  SID=$(grep -i '^mcp-session-id:' /tmp/claude-ping.h | cut -d' ' -f2 | tr -d '\r')
  # 75 s: mcp-go's default heartbeat is 30 s, so two would show.
  curl -s -N --max-time 75 http://127.0.0.1:18082/mcp -H 'accept: text/event-stream' ${SID:+-H "mcp-session-id: $SID"} -w '\nHTTP %{http_code}\n' > /tmp/claude-ping.out
  docker rm -f claude-ping >/dev/null
  echo "$1: pings=$(grep -c '"method":"ping"' /tmp/claude-ping.out) $(tail -1 /tmp/claude-ping.out)"
}
probe_ping ghcr.io/victoriametrics/mcp-victoriametrics:v1.22.0 VM_INSTANCE_ENTRYPOINT
probe_ping ghcr.io/victoriametrics/mcp-victorialogs:v1.11.0 VL_INSTANCE_ENTRYPOINT
```

If the VictoriaMetrics image also needs `VM_INSTANCE_TYPE=single`, add `-e VM_INSTANCE_TYPE=single` (as `mcp-victoriametrics.yaml:41-42`).

- [x] **Step 2: decide**

| Result for a server | Action |
|---|---|
| `pings=0` (a 405 on the GET, or a stream with no ping in 75 s) | remove the `MCP_HEARTBEAT_INTERVAL` env entry and its four comment lines from that server's manifest; write one comment in their place: `# No MCP_HEARTBEAT_INTERVAL: <version> sends no server-to-client ping on a stateless GET (measured 2026-12-03, F29).` |
| `pings` ≥ 1 | keep the switch; change the comment's last sentence to `Kept on v<version>: it still pings (measured <date>).` |

Through the gateway the backend is `Stateless`, which has no notification stream at all; the direct measurement is the stricter one, which is why it decides.

- [x] **Step 3: verify and commit**

```bash
kubectl kustomize infrastructure/base/agent-mcp >/dev/null && echo rendered
git add infrastructure/base/agent-mcp
git commit -m "chore(agent-mcp): drop the mcp-go ping switch where the server no longer pings"
```

(or `docs(agent-mcp): keep the mcp-go ping switch, re-measured on the new versions` when both still ping). Put both `probe_ping` output lines in the PR description.

---

### Task 7: runbook rows, `task check`, the pull request

**Files:**
- Modify: `docs/runbooks/agent-factory/06-mcp.md` (the "Live checklist" section the bump added)

- [x] **Step 1: add the adoption rows** under the bump's table:

```markdown
### Adoption (written 2026-12-03, not yet run)

| # | Check | Command | Expected |
|---|---|---|---|
| A1 | The model rule reads `llm.requestModel` | a reviewer-class call with a model outside its profile (runbook 04's refusal step) | `403`, and the access log line names `jwt.sub` |
| A2a | A Secret read is a tool error | `sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"flux-operator-mcp_get_kubernetes_resources","arguments":{"apiVersion":"v1","kind":"Secret"}}'` | `HTTP 200`, `"isError":true`, the message names `kind`; no call in `flux-operator-mcp`'s log |
| A2b | Tool output is masked | `sh /tmp/mcp.sh internal-reviewer tools/call '{"name":"mcp-victorialogs_query","arguments":{"query":"token=","limit":5}}'` | no `token=<value>` in the answer; `[MASKED:pair]` where one was |
| A2c | The guardrail and the Allow list both apply | `kubectl get agentgatewaypolicy -n agent-system guardrails-mcp agentgateway-mcp-internal -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.ancestors[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'`, then Step 5's denied call | both `True`; the denied call still answers `-32602` (two policies set `backend.mcp` on different targets: the offline tests cannot see the controller's merge) |
| A3 | A target is contacted only for its roles | `sh /tmp/mcp.sh internal tools/list`, then `kubectl logs -n runlore deploy/runlore --since=1m \| grep -c mcp` | no `runlore-kb_` tool for the implementer probe; `0` requests at RunLore |
| A4 | The per-run limit | 85 `tools/call` in a loop from the probe (`for i in $(seq 85); do sh /tmp/mcp.sh internal tools/call '{"name":"flux-operator-mcp_search_flux_docs","arguments":{"query":"x"}}' \| grep -c '"isError":true'; done \| sort \| uniq -c`) | tool errors appear after the bucket empties (two replicas: up to twice the bucket); `tools/list` still answers |
| A5 | MCP server versions | `kubectl get pods -n agent-system -o jsonpath='{range .items[*]}{..image}{"\n"}{end}' \| grep mcp` | the three new digests; `mcp-victoriametrics` memory under its limit after 10 min (`kubectl top pod`) |
| A6 | A triager's real `tools/call` rate | `sum by (ar_agent) (rate(agentgateway_mcp_requests_total[5m]))` on a triager run, once Maku's cluster tools ship | recorded; the 60/min, burst 20 value is revisited against it |
```

Check the metric name in A6 against `infrastructure/base/agent-gateway/vmpodscrape.yaml` before committing; use the name it relabels.

- [x] **Step 2: evidence**

```bash
git fetch origin && git rebase origin/main
docker info >/dev/null && task check 2>&1 | tee /tmp/claude-task-check-adopt.log | tail -40
grep -E 'test-agent-capabilities(-wire)?|test-gen-capabilities|test-agent-mcp-scope' /tmp/claude-task-check-adopt.log
```

Expected: exit 0; each of the four suites `PASS`, none `SKIP`. Then `pre-commit run --from-ref origin/main --to-ref HEAD`: all hooks pass.

- [x] **Step 3: commit; PR creation is prohibited for this offline execution**

```bash
git add docs/runbooks/agent-factory/06-mcp.md
git commit -m "docs(runbooks): add the adoption checks to runbook 06's live checklist"
```

PR title `feat(agent-gateway): adopt requestModel, MCP guardrails, conditional targets and a tool-call rate limit`, in English, with: the outcome of F1 to F3; the gzip measurement (Task 1); the mask table and its gitleaks comparison; the `probe_ping` lines; "no shadow mode exists for local rate limits in 1.8.1: enforced at 60/min, burst 20, revisited after the first live session"; the tail of `task check`; "Live proof: runbook 06, rows A1 to A6, next live session (U4)."

## Self-review against the spec

| Spec item | Task |
|---|---|
| A1 `llm.requestModel` | 1 |
| A2 response masking, request refusal as a tool error, replaces `capabilities-mcp-internal` | 2 |
| A3 `targets[].condition` from the profiles | 3 |
| A4 60/min, burst 20, key `jwt.sub`, tool error | 4 |
| Generated, `test-agent-capabilities` fails on a hand edit | 2, 3, 4 (unit cases "removed by hand is drift"; the suite re-renders the whole file) |
| Mask patterns reuse the platform's redaction; the plan names the source | 2 (Maku `internal/redact`, gitleaks v8.30.1) |
| One wire case per feature | 1, 2, 3, 4 |
| MCP server versions | 5 |
| F29 removed only if no ping | 6 |
| Shadow first where the feature allows | not possible on 1.8.1; stated in Global notes and the PR |
