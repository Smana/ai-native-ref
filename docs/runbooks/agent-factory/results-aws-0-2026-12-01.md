# Runbook 34 & aws-0 consolidation results — 2026-12-01

Live validation ledger for [Runbook 34](34-aws-0-vertex-federation.md) (AWS→GCP keyless Gemini on
Vertex AI) and the 2026-12-01 `aws-0` platform consolidation pass on Maku `v0.58.1` and
`ai-native-ref` `v4.1.20`. Every number below comes from the cluster or API query cited beside it.

| Item | Value |
|---|---|
| Cluster | `aws-0` (AWS EKS, `eu-west-3`) |
| Platform | `ai-native-ref` `v4.1.19` → `v4.1.20` (`#663`), Maku `v0.58.1` (broker, factory, run-controller, gateway, harnesses) |
| Served repositories | `Smana/cloud-native-ref`, `Smana/ai-native-ref`, `Smana/runlore-kb`, `Smana/runlore`, `Smana/image-gallery` (all fenced to `aws-0`) |
| `maku repo check` | 5/5 PASS on `cloud-native-ref`, `ai-native-ref`, `runlore`, `runlore-kb`; 4/5 on `image-gallery` (missing `maku/merge-gate` branch ruleset on `main`) |

## Summary

| Track | Result | Evidence |
|---|---|---|
| Runbook 34 · AWS→GCP keyless Vertex AI Gemini | **PASS** | Steps 0–6 green; Open Question #1 resolved (direct `principalSet`, zero SA impersonation); 70 min token refresh **8/8 HTTP 200**; `private_key` count `0`; `cloud-native-ref#2968` marked ADR-0063 `Accepted` |
| Runbook 30 L1 · Vision D0 & gateway cost parity | **PASS** | Vision D0 4/4 (`gemini-standard`, `gemini-light`, `internal/agent-default` 200 `'Red'`; `public/agent-default` 400 negative control); `cost-crosscheck.py --day 20261201` `$0.000000` diff on every factory run (`$2.88` day total) |
| `maku#798` auto-fallback & `workflow:thorough` on Gemini | **PASS** | Task `h6makojj` (`#667` → PR `#669`): 3 stages (`implementer` → `security-reviewer` → `reviewer`) on `gemini-4-neon`, 6/6 `agent-checks`, CI green, `maku/merge-gate` → `AwaitingHuman` (`$0.465`, `398,574` tok) |
| Runbook 33 · `maku-browser` (OpenCode leg) | **PASS** | Task `mq3cggf4` (`#673` → PR `#674`): 2 PNG screenshots stored & served behind OAuth with `nosniff` + `sandbox` CSP, 2× `url_refused`, Chromium `kill -9` survived, reviewer linked `#screenshots` |
| Runbook 33 · `maku-browser` (OpenHands leg) | **BLOCKED (`maku#855`)** | Task `yzogdde5` (`#668`): `browser` sidecar healthy on `127.0.0.1:9223`, but `fastmcp` multi-server prefixing (`platform_*`, `browser_browser_*`) mismatches `pod.go` allowlist → 100% `mcp.write` denials |
| Loopback Postgres sidecar (`image-gallery`) | **PASS** | Task `g6cqu3ce` (`image-gallery#85` → PR `#86`): `postgres:15.20` inside gVisor on `127.0.0.1:5432` (zero Docker), 4 migrations verified twice, 7/7 CI green; also proved `stepUp: ask` & Spot `pod_lost` recovery |
| Workflows (`plan-first`, `report`, `review`, `stepUp`, `#776`) | **PASS** | `34sgrbou` (`plan-first` + `maku cancel --discard`), `w2mhydw7` (`outcome: report`), `t4weiqrn` (`factory/review` on `cloud-native-ref#2969`), `yzogdde5` (`stepUp: auto`), `#674` (`#776` one-time comment-review reply) |
| RunLore A2A B9 + `dataClass: internal` + `kb_search` | **PASS** | Task `oh7qaleq` (`cloud-native-ref#2965`): triager `2trosxxb` (`claude-opus-5-5`, `$0.36`, `303k` tok) diagnosed real `vmalert-victoria-logs` `:8429` bug, posted `factory/publish` gate; fixed in `cloud-native-ref#2969` |
| Multi-repo `coordination_plan` (`mode: plan`) | **PASS** | `/mcp` `coordination_plan` returned hashed 2-repo plan `cp5f4pgl` with nothing filed |
| `MergePolicy` dual-evaluation (`classAuthority: repository`) | **HOLD (DO NOT CUT OVER)** | `cloud-native-ref` is `InSync=False (Diverges)` on all 6 classes (omits 7 host-only `&host-gate-paths` `protectedFiles` and sets `docs: disabled` vs central `shadow`) |

## Runbook 34 — AWS→GCP keyless Vertex AI Gemini

| Step | Expected | Observed | Verdict |
|---|---|---|---|
| 0. Prerequisites | `xplane_vertex_predict_v3` has `aiplatform.endpoints.predict`; `aiplatform.googleapis.com` enabled | Verified on `ogenki-435905`; `ai-native-ref` pinned at `v4.1.20` (`#663`), `cloud-native-ref` at `#2966` | **PASS** |
| 1. Host WIF pool | Pool `aws-workloads`, provider `aws-account`, condition matching `xplane-model-gateway-iam-role` | Applied via `opentofu/shared/aws-gcp-federation`; direct `principalSet` bound to `xplane_vertex_predict_v3` (Open Question #1 resolved: zero GCP SA impersonation needed) | **PASS** |
| 2. Cluster EPI & pods | `EPI xplane-model-gateway` `Synced`/`Ready`; `deploy/model-gateway` `2/2` Ready | `EPI` `Ready=True`; after `#663` (`v4.1.20`) fixed `aws-creds` exec probe timeout (`http.client`, `timeoutSeconds: 5`, `limits.cpu: 250m`) and pods rolled after EPI association existed, `model-gateway` ran `2/2` Ready with 0 restarts | **PASS** |
| 3. `aws-creds` sidecar | `pod-identity ['AccessKeyId', 'Expiration', 'SecretAccessKey', 'Token']` | Returned exact keys from `http://127.0.0.1:8099/latest/meta-data/iam/security-credentials` | **PASS** |
| 4. Plain & vision calls | HTTP 200 on `gemini-light` and `gemini-standard` | HTTP 200 on `gemini-4-hydrogen` (`gemini-light`) and `gemini-4-neon` (`gemini-standard`); 0 Vertex 4xx/5xxs | **PASS** |
| 5. 70 min token refresh & keyless check | 7+ calls across 1 h all HTTP 200; `private_key` count `0` | **8/8 HTTP 200** from `21:07:19Z` to `22:17:42Z` (every 10 min across the 1 h Google token refresh boundary); `kubectl -n agent-gateway get pod <pod> -o yaml \| grep -ci private_key` = `0` | **PASS** |
| 6. Close-out | Record ledger; move ADR-0063 to `Accepted` | This ledger; ADR-0063 marked `Accepted` in `Smana/cloud-native-ref#2968` | **PASS** |

### Vision D0 matrix & gateway cost parity (Runbook 30 L1)

| Alias / listener | Served model | Result |
|---|---|---|
| `public/gemini-standard` | `gemini-4-neon` | HTTP 200 — `'Red'` |
| `public/gemini-light` | `gemini-4-hydrogen` | HTTP 200 — `'Red'` |
| `internal/agent-default` | `claude-opus-5-5` | HTTP 200 — `'Red'` |
| `public/agent-default` (negative control) | `glm-5.3` (text-only) | HTTP 400 (expected refusal) |

`scripts/ops/cost-crosscheck.py --day 20261201`: `$0.000000` difference between `model-gateway` access
logs and `agent-factory` task ledger across every factory run (both Vertex AI Gemini and Z.ai GLM;
`$2.88` day total).

### Gemini end-to-end (`maku#798` auto-fallback & `workflow:thorough`)

- **Task `h6makojj`** (`Smana/ai-native-ref#667` → PR `#669`, closed after verification): requested
  `model:gemini-standard` + `workflow:thorough` without specifying `harness:openhands`.
- Maku automatically fell back from default OpenCode to OpenHands (`maku#798`).
- Completed all 3 stages on `gemini-4-neon`:
  1. `implementer` (`oy2bmamn`): `$0.313`, 6/6 `agent-checks` pass
  2. `security-reviewer` (`udahjfqf`): `$0.099`, ran with **no** `browser` sidecar
  3. `reviewer` (`xqs3tt3i`): `$0.113`, approved
- Total: `$0.465`, `398,574` tokens, CI green, `maku/merge-gate` evaluated → `AwaitingHuman`.

## Runbook 33 — `maku-browser` verification

### OpenCode leg — PASS (`mq3cggf4`, `#673` → PR `#674`)

- **Local preview note:** `ai-native-ref/website/` uses the Hextra Hugo theme, which calls
  `resources.GetRemote` against `cdn.jsdelivr.net` (blocked by the sandbox egress proxy). A prior
  drill (`q4a6emzp`, `#672`) spent 78 steps retrying Hugo CDN fetches before being discarded via
  `maku cancel q4a6emzp --discard`. Serving a static local Python `http.server` preview on
  `127.0.0.1` worked cleanly.
- **Screenshots & storage:** Captured 2 dark-mode PNG screenshots (`n=2` `37,188` bytes, `n=3`
  `37,241` bytes, `1280×800`, `vision: false`, stored in Postgres `run_screenshots`).
- **Authenticated room gallery API:**
  - `GET /api/rooms/mq3cggf4/screenshots` → HTTP 200 (2 items with digests)
  - `GET /api/rooms/mq3cggf4/screenshots/<digest>` → HTTP 200 `image/png`,
    `X-Content-Type-Options: nosniff`, `Content-Security-Policy: default-src 'none'; sandbox`
  - Unauthenticated request → HTTP 302 OAuth redirect
- **Egress & memory boundaries:**
  - Logged 2× `url_refused` in `maku-browser` for `https://example.com` and
    `http://169.254.169.254/`.
  - Survived `kill -9` on Chromium (`PID 132`) with zero pod restart. Note: the minimal
    `maku-browser` image omits `pgrep` and `/bin/kill`; locate the Chromium PID via
    `/proc/[0-9]*/cmdline` and use the shell builtin `sh -c 'kill -9 <pid>'`.
- **Diff & reviewer verdict:** Diff touched only `website/assets/css/custom.css` (0 committed
  images). Reviewer `35uwfofu` approved and posted:
  `Screenshots: 2 taken by the agent, in the room: https://rooms.priv.aws.ogenki.io/r/mq3cggf4#screenshots`.
- **`#776` one-time comment-review reply:** Submitted two plain `COMMENT` GitHub reviews on `#674`.
  Maku replied once (`<!-- agent-factory scope=mq3cggf4 event=comment-review -->`) after the first
  review (14 s) and remained silent after the second review.

### OpenHands leg — BLOCKED (`Smana/maku#855`)

- Task `yzogdde5` (`#668`, `harness:openhands`) started the `browser` sidecar cleanly on
  `127.0.0.1:9223`, proving the sandbox plumbing, but hit 100% `mcp.write` denials on every room
  and browser tool.
- Root cause: OpenHands `fastmcp` exposes tools bare when 1 MCP server is configured, but prefixes
  every tool (`platform_room_*`, `browser_browser_*`) when 2 MCP servers (`platform` + `browser`)
  are present. `internal/runctl/pod.go` sets `MCP_READ_ONLY_TOOLS=room-broker__*` (mismatched server
  key) and omits all `browser__*` tools. Tracked in `Smana/maku#855`.

## Loopback Postgres sidecar (`Smana/image-gallery`)

- **Task `g6cqu3ce`** (`Smana/image-gallery#85` → PR `#86`, 7/7 CI green): ran `postgres:15.20`
  sidecar inside gVisor on `127.0.0.1:5432` with zero Docker daemon.
- Implementer `rs5ryabe` (`$0.643`) ran all 4 database migrations cleanly twice and opened PR `#86`.
- Simultaneously verified:
  - **`stepUp: ask`:** surfaced `mode: offered` (`budget-task`) cleanly.
  - **Spot disruption recovery:** survived EKS Spot SIGTERM (`pod_lost`) and resumed on a fresh run.

## Workflows, RunLore A2A, APIs & MergePolicy

| Capability | Task / Ref | Observed | Verdict |
|---|---|---|---|
| `plan-first` + `maku cancel --discard` | `34sgrbou` (`ai-native-ref#671`) | Scoper (`8,545` tok) posted bounded plan + `factory/plan-proposed`, paused in `AwaitingHuman`; `--discard` cleaned issue, branch, and room | **PASS** |
| `outcome: report` | `w2mhydw7` (`ai-native-ref#670`) | Triager (`130,687` tok, OpenCode `glm-5.3`) posted 4-file citation report with zero branch/PR | **PASS** |
| `outcome: review` (`factory/review`) | `t4weiqrn` (`cloud-native-ref#2969`) | Reviewer `s5evhyyt` (`glm-5.3`, `$0.065`, `141,197` tok) ran 11/11 `agent-checks` in `272.8 s`, posted `Agent review: approved` + `review-posted` comment (`Done`), zero branch/PR | **PASS** |
| `stepUp: auto` | `yzogdde5` (`ai-native-ref#668`) | `standard` auto-stepped up to `careful` on `budget-run` | **PASS** |
| RunLore A2A B9 + `dataClass: internal` + `kb_search` | `oh7qaleq` (`cloud-native-ref#2965`) | Triager `2trosxxb` (`claude-opus-5-5`, `$0.36`, `303k` tok) called `kb_search`, diagnosed real `vmalert-victoria-logs` `:8429` misconfig, kept internal proposal in tailnet room `oh7qaleq`, and posted `factory/publish` gate; fixed in `cloud-native-ref#2969` | **PASS** |
| Multi-repo `coordination_plan` (`mode: plan`) | `cp5f4pgl` | Authenticated `/mcp` call returned hashed 2-repo `CoordinationPlan` with nothing filed | **PASS** |
| Authenticated REST & CLI surface | `maku doctor`, `/api/install`, `/api/needs`, `/api/routines`, `/api/policy/...` | Broker & factory both `v0.58.1` (zero skew); `needs/v1` and policy endpoints returned 200; `maku start` dry-run planner answered on `glm-5.3` | **PASS** |
| `MergePolicy` dual-evaluation (`classAuthority: repository`) | `Repository/cloud-native-ref` | `InSync=False (Diverges)` on all 6 classes: repo `.github/agent-factory.yaml` omits 7 host-only `&host-gate-paths` `protectedFiles` and sets `docs: disabled` vs central `shadow`. Keep `classAuthority: central` until aligned | **HOLD** |

## Maku defects discovered live

| Issue | Severity | Root cause & status |
|---|---|---|
| `Smana/maku#854` | Critical | Vertex AI Gemini 4 embeds base64 thought signatures in `tool_call_id` (`2.9–3.6+ KB`), exceeding PostgreSQL B-tree's 2,704-byte limit on partial index `events_tool_results` (`SQLSTATE 54000` → HTTP `503 log_unavailable`), wedging `room-bridge` batches and causing the 10-min stall seen on 2026-11-27 (`#622`). Fix: index `md5(payload ->> 'callId')` |
| `Smana/maku#855` | Critical | OpenHands `fastmcp` multi-server prefixing (`platform_*`, `browser_browser_*`) mismatches `pod.go` `MCP_READ_ONLY_TOOLS=room-broker__*` and omits `browser__*` tools, blocking Runbook 33 on OpenHands |
| `Smana/maku#856` | High | `maku-gateway` and `ai-native-ref` `policies-identity.yaml` 429 response rewrite checks only `response.code == 429 && !("content-type" in response.headers)`, masking upstream Z.ai streaming 429s as `gateway_budget_exhausted`. Fixed in `ai-native-ref` by requiring `default(response.headers["x-ratelimit-remaining"], "") == "0"` |
| `Smana/maku#797` | Medium | `Classify.pin()` skips `model:`/`harness:` pins on `outcome: review` and `outcome: report`; `ResolveModelPin` pins only `[implementer, reviewer]` |
| `Smana/maku#811` | Low | Closing `#664`/`#666` (even with `factory/stop`) left `bkkmylyv`/`dr5omsjb` retrying in `Queued` until explicitly cancelled with `maku cancel` |
