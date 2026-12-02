# Live validation results — `aws-0`, 2026-12-02 (Maku `v0.59.0-rc.1` → `v0.59.0-rc.3`)

> Summarised on the public status page: <https://maku.build/docs/status/>.
> See also the Maku status page, <https://maku.build/docs/status/>, which promotes these proofs to live.

## Scope & cluster state

- **Cluster:** `aws-0` (EKS `eu-west-3`, gVisor sandboxes, CNPG Postgres, VictoriaMetrics `:8428`, Cilium default-deny egress, ZITADEL OIDC + `rooms-oauth2-proxy`, Slack Hardened Events API `transport: events`).
- **Release progression verified:**
  - `v0.59.0-rc.1` (`ai-native-ref` `v4.1.21`, `cloud-native-ref#2970`, plus `cloud-native-ref#2971` stopping an `agent-factory` HelmRelease flap from a stray tracked `ocirepo-agent-factory.yaml`).
  - `v0.59.0-rc.2` (`Smana/maku#862–#866`, `ai-native-ref` `v4.1.22` / `#688`, `cloud-native-ref#2972`).
  - `v0.59.0-rc.3` (`Smana/maku#867–#869`, `ai-native-ref` `v4.1.23` / `#702`, `cloud-native-ref#2976`).
- **Post-session cluster hygiene:** Zero skew across all 4 HelmReleases (`agent-factory-crds`, `room-broker`, `agent-factory`, `model-gateway`), all 5 Deployments (`room-broker`, `rooms-oauth2-proxy`, `agent-factory`, `run-controller`, `factory-slack-app`), and local `maku` CLI (`v0.59.0-rc.3`). All temporary drill issues, PRs, branches, and lessons were stopped/closed; `Smana/image-gallery#86` remains open intentionally for owner review.

---

## Live proof matrix

| Area / Check | RC | Result | Evidence |
|---|---|---|---|
| **Zero-skew & `/api/install`** | `rc.3` | **PASS** | `broker=v0.59.0-rc.3`, `factory=v0.59.0-rc.3`, `reachable=true`, `capabilities={routines,policies,approvalMemory,learning: true}`, `unsafe=[]`, `maku version` → `v0.59.0-rc.3`. |
| **Bug `#854` (`events_tool_results` md5 index)** | `rc.1` | **PASS** | CNPG migration `20261211120000` applied; `23fbf7zc` stored 2,299 B Gemini thought-signature `callId`s with 0 `SQLSTATE 54000` errors. |
| **Bug `#855` (OpenHands `fastmcp`) + `#3` (`browsergate` strips `filename`)** | `rc.1` + `rc.2` | **PASS** | 0 `mcp.write` denials across OpenHands runs; Drill 3A (`x3clut7d`, PR `#690`) captured inline PNG in `run_screenshots` after `#863` stripped `filename`. |
| **Bug `#856` (`maku-gateway` 429 CEL)** | `rc.1` | **PASS** | All 3 listeners scope 429 rewrite to `x-ratelimit-remaining == "0"`; live Vertex 429 passed through as `model_unavailable_quota`. |
| **Learning Slice 1 (teach, recall, resume, stop)** | `rc.1` + `rc.2` | **PASS** | 6 tables live; teach/edit/`409 version_conflict`/stop/resume + `/factory remember`/`forget`; A/B recall vs `--without-lessons` (`64oss274` PR `#687` carried `Agent-Lessons: L-2` vs `fblbmfay` PR `#681` omitting it); Drill 3A (`x3clut7d`) proved `#864` resumed run `p3oc3lu6` (`trigger=resume`) called `recallFor` and wrote its own `lesson_recall_runs` row. |
| **Learning Slice 2 (`not_relevant` dedup, `codify` PR)** | `rc.2` + rulesets | **PASS** | `#862` fixed duplicate `not_relevant` metric over-counting (2 identical votes on `4jdxmboi` → 1 DB row, VictoriaMetrics `maku_learning_actions_total{action="not_relevant"}` delta `1.0`). After updating `Smana/ai-native-ref` rulesets (`agent-merge` `25337677` + `agent-branches` `25337679`) to allow `ogenki-agent-merger` on `maku/codify-*` & `factory/promote-*`, `maku learning codify L-9` opened PR `#701` (`created: true`, `codifyPR: 701`); closed & cleaned up cleanly. |
| **PR footer preservation (`gh pr edit`) & `ResumeNotice`** | `rc.2` | **PASS** | Drill 3A PR `#690`: `gh pr edit 690 --body-file -` without footer restored all 5 `Agent-*` footer lines (`#863`); real `PodLost` displayed spot reclaim/eviction notice (`#864`). |
| **Stage H1 `audit` hardening** | `rc.1` + `rc.2` | **PASS** | Canary token verified, `inputTrust` populated, `output_shadowed` emitted for `push` and `pr`, VictoriaMetrics `sum by (output) (maku_factory_hardening_shadow_total) = 2`. |
| **Upkeep routines (`maxCostUSD` ceiling, `PromptSHA`, `--repo`)** | `rc.2` | **PASS** | Live `doc-drift` run `4jdxmboi` (`glm-5.3`) reached `1,112,297` tokens (5.7× old `196k` cap) and stopped cleanly at `$0.369351 >= $0.333333` (`limit="run-usd"`, `#866`); 3-way `PromptSHA` exact match (`4d5f2fd5ad59`); `maku routine status/history/run --repo` all exit 0 (`#862`). |
| **Default spec & multi-PR `dependsOn` (`#824`)** | `rc.2` | **PASS** | MCP `handoff({issues})` + `POST /api/handoffs/.../start` filed `#697` & `#698`; `#697` (`zte7puxo`) ran and opened PR `#699`; `#698` (`jjb6rha4`, `spec.dependsOn=[697]`) stayed `Triaged / waiting_dependency` with `0` runs. |
| **`outcome=report` (read-only OpenCode `triager`)** | `rc.2` | **PASS** | `#695` (`finpwhr5`) listed all 3 pin files under `tooling/base/agent-factory/` and ended `Done / findings_posted` with zero PR/branch. |
| **`outcome=plan-first` + `/factory plan approve`** | `rc.2` | **PASS** | `#696` (`5i6v23xz`) paused at `AwaitingHuman / plan_review`, resumed on `/factory plan approve`, and OpenCode opened PR `#700` (`25,623` tokens). |
| **`factory/review` on PR** | `rc.2` | **PASS** | `owvnpjw6` (`outcome=review`) on PR `#699` ran read-only reviewer `browqzg7` and ended `Done / review_posted` with verdict `approve` on `1d25c949...`. |
| **Multi-repository coordination (`plan` mode)** | `rc.2` | **PASS** | Live MCP `coordination_plan` returned canonical SHA-256 `CoordinationPlan` `okx7qozt` across `Smana/ai-native-ref` → `Smana/cloud-native-ref` (`beforeDependents: true`, typed acceptance checks, zero mutations, `16.5 s`). |
| **Slack v5 Hardened Events API (`transport: events`)** | `rc.2` + `rc.3` | **PASS** *(see open finding #1)* | Edge probes (`403` human bearer on `/api/chat/verify`, `401` unsigned/bogus-signed `POST /slack/events`, `404` `GET /slack/events`). Live interactive on `rc.3`: App Home, DM `status` & Lock 3 public-only repos, `Planning failed.` placeholder on failure, `>15 s` plan completion (`15.47 s`, `#868`), thread re-plan (`make the issue title shorter`), `Quick` pin, signed `confirm:task` (`#703` / `jqnrgcez`, `signed=true result=filed` on replica `nkp45`, `#868`), filed-thread `@factory status`, signed `confirm:stop` (`signed=true result=stopped` on replica `tdh2t`), live `room.ended` webhook narration (`@Smana Ended: stopped · $0.39 of $2.00 · 5 min`). |
| **Web UI Option A IA (`#865`) & Perf (`#869` + `oauth2-proxy`)** | `rc.3` | **PASS** | All 16 SPA routes HTTP 200 + CSP + P18 enforced. Perf gains (`rc.2 → rc.3`): `/assets/app.js` `535 KB → 179 KB` gzip (unauth bypasses `oauth2-proxy`, `0 B` `304` in `51 ms`); `/assets/app.css` `103 KB → 17.4 KB` gzip; cold `/api/rooms` `921 → 45 ms` (20×), `/api/routines` `2599 → 1003 ms` (2.6×), `/api/policy/repositories/Smana/ai-native-ref?summary=1` `1630 → 457 ms` (3.6×), `cloud-native-ref?summary=1` `1804 → 586 ms` (3.1×). Owner confirmed UI responsiveness much improved. |

---

## Open findings & follow-ups for next session

1. **Planner `glm-5.3` occasionally omits `issues[0].class` on vague prompts:**
   - Observed live on `rc.3` (`17:39:19Z`, `duration=15.465 s`): `reason="planner_invalid" cause="planner_invalid: issues[0].class: empty, the reply names the class it belongs to"` on `@factory in Smana/ai-native-ref, add a short note about maku version to docs/runbooks/agent-factory/status.md`.
   - Because initial drafting refused, live Slack `accept the rest` was not exercised end-to-end on `rc.3` (the Bug `#8` `ReasonRefusal` panic fix and `## Decisions` validation are shipped and unit-tested in `Smana/maku#867`).
2. **`Smana/cloud-native-ref#2975` ruleset test sync:**
   - Live `Smana/ai-native-ref` rulesets (`25337677`, `25337679`) are updated and proven via `codify` PR `#701`.
   - Mirror PR `Smana/cloud-native-ref#2975` still needs `scripts/ci/tests/test-agent-branch-ruleset.sh` and `scripts/ci/tests/test-agent-merge-ruleset.sh` updated for `refs/heads/maku/codify-*` and `refs/heads/factory/promote-*`.
3. **Website refresh before final `v0.59.0` (`Smana/maku`):**
   - Capture fresh Day + Night screenshots of the Option A Web UI (`Rooms`, `Room detail`, `Policies`, `Routines`, `Routine catalog`, `Learning`).
   - Re-link **Learning** (teach-first Repository Lessons copy + screenshots, removed during slice-0 cleanup `74f31add`) on `website/layouts/home.html`, `website/content/docs/_index.md`, `website/content/docs/use/_index.md`, and `website/content/docs/reference/_index.md`.
   - Promote newly live-proven rows in `website/content/docs/status.md` (`state="shipped"` → `state="live"`), linking to this ledger.
4. **Local workstation CLI skills:**
   - `~/.claude/skills/maku-handoff` and `~/.agents/skills/maku-handoff` remain at `v0.54.4`; run `maku setup claude` / `maku setup codex` to refresh them.
5. **Hard stops preserved:**
   - Do not tag final `v0.59.0` without explicit owner sign-off.
   - Keep `classAuthority: central` (`cloud-native-ref` diverges on 6 classes), keep `Smana/image-gallery#86` open, and keep Slack on `transport: events`.
