# Maku live evidence on gcp-0 — 2026-12-18

What the reference install showed on 2026-12-18, read from the broker after the runs had finished.
The broker and the factory served Maku v0.64.0 when the evidence was read. The runs themselves ran
earlier that day: the triager on factory v0.62.0, the headlamp task's last reviewer on v0.63.0.
Every row was read through the broker's API, its `/mcp` endpoint, the Web UI, or the pull request on
GitHub, using a maintainer's token. The morning's rows start nothing: they prove only what the
day's real work exercised. The afternoon's rows come from tests started for this record, on
Maku v0.64.0 ([Live tests](#live-tests)). The evening's rows cover the switches the day's work left
off, each turned on for its test and reverted after ([Evening tests](#evening-tests)); three fixes
they led to were checked again on Maku v0.64.1 ([Re-checks on v0.64.1](#re-checks-on-v0641)).

Results: morning and afternoon **PASS** 13, **PARTIAL** 2; evening **PASS** 13, **PARTIAL** 3;
re-checks on v0.64.1 **PASS** 3.

## Rooms read

| Room | Repository | Task | Outcome |
|---|---|---|---|
| `z23je6sc` | `Smana/headlamp-crossplane-trace` | issue #111, pull request #126 | Merged at 13:17 UTC by the merger App |
| `dn2vmsjt` | `Smana/cloud-native-ref` | RunLore finding, issue #3076 | Escalated: the triager spent its run budget |

## Results

| Check | Room | Result | Notes |
|---|---|---|---|
| Room page: Now band, run view, animated rail | `z23je6sc`, `dn2vmsjt` | PASS | On v0.64.0 both rooms lead with the Now band (status, the latest step, budget and merge lines). The transcript switches between **Narrative** and **Activity**. Clicking the rail's `implementer` node opened that run's own view under an **All runs** bar. The view opens below the fold and the page does not scroll to it. Captured in Maku's docs screenshots. |
| Read-only cluster MCP tools for a triager run | `dn2vmsjt` | PASS | Triager run `7hwd34zm` called the cluster tools through the broker's proxy: `cluster_flux-operator-mcp_get_kubernetes_resources` ×3, `cluster_mcp-victoriametrics_query` ×4, `cluster_mcp-victoriametrics_query_range` ×2, `cluster_mcp-victoriametrics_alerts` ×1, plus `platform_kb_search` and `platform_kb_get`. Twelve tool calls succeeded and two failed. |
| Run skills for implementer runs | `z23je6sc` | PASS | Implementer runs `2a3bu5sz` and `rmfxfzou` were offered one skill and loaded `crossplane-v2-plugin-conventions`, pinned at default-branch commit `5df5dc4`. The room's `summary/v1` lists it under `skills`. |
| Approval after a requested revision | `z23je6sc` | PASS | The first reviewer `6p6bdp36` approved head `24f29af`, then a maintainer requested changes on it (12:01 UTC). Round 2 ran implementer `vcmpjy2b`, then reviewer `3266x2ec` approved. The maintainer approved the revised head `e017932` (13:17:23 UTC), and the merger App merged it 15 seconds later. |
| A run stopped at its budget keeps its work; the next run continues it | `z23je6sc`, `dn2vmsjt` | PASS | In `z23je6sc`, implementer runs `2a3bu5sz` and `rmfxfzou` ended `budget-run`, each leaving a `chore(agent): checkpoint, the sandbox is stopping` commit (`7540731`, `6a072cf`) on `agent/z23je6sc`. The third, `dlijgh2n`, was told: "Its work is saved on branch agent/z23je6sc … continue from it; do not start over". It finished on that branch. The round 2 implementer was told to update pull request #126 and never open a second one. In `dn2vmsjt`, the Now band names the saved branch and says a maintainer comments `/factory retry` to continue. |
| Merges record their path; priced runs bind in dollars | `z23je6sc` | PASS | `status.policy.mergedHow` is `approved`. `status.spend` holds $4.12 of a $5.10 limit, marked final. The token budget beside it was spent past its limit (9.3 M of 3 M). |
| Pull request evidence | `z23je6sc` | PASS | `status.evidence` names the head `e017932` and holds the sandbox steps with result, seconds and CI name (`npm-install`, `tsc`, `lint`, `test`, `storybook-build`, all pass, 171 s). Pull request #126 carries one **Evidence for e017932** comment from the factory App. |
| Direct MCP connection to the broker | — | PASS | An OAuth bearer token on `/mcp`: `initialize` answered with the server's instructions. `tools/list` returned 12 tools: `start`, `wait`, `answer`, `cancel`, `task`, `inbox`, `handoff`, `rooms_list`, `room_tail`, `room_fork`, `notes`, `steer`. |
| Speak-human MCP answers | — | PARTIAL | `inbox` and `task` answered with a Markdown block annotated for the user, and `task z23je6sc` read "Finished: #111 …, Merged · 8 h 51 min · $4.12" with links. A refusal from the catalogue was not observed. |
| Reviewer refused by its provider | `z23je6sc` | PARTIAL | Reviewers `5xgj3xdg`, `cduo4lcr` and `55xbpjey` ended `model_unavailable_quota` (Gemini). The fourth, `3266x2ec`, approved, and nothing merged before it. Whether the factory held the task, rather than simply retrying, is not recorded. |

## Live tests {#live-tests}

Started on purpose in the afternoon, on factory and broker v0.64.0, against
`Smana/headlamp-crossplane-trace`: one umbrella issue and two small README tasks under it.

| Room | Task | Outcome |
|---|---|---|
| `bklruuaj`, then `h2tlgebs` | issue #131, Troubleshooting section, pull request #133 | Merged at 18:00:54 UTC by the merger App |
| `7a5djvsi`, then `hwohzcsn` | issue #134, Compatibility section | Steered while its implementer ran |

| Check | Room | Result | Notes |
|---|---|---|---|
| Projects | — | PASS | Issue #132, labelled `factory/project` (the factory's `projects.label`), became project `kpd3nygw` on `/projects`: its members #131 and #134 as GitHub sub-issues, progress, and one item needing the maintainer (#133's approval). The label did not exist in the repository and was created first. |
| Answering the scoper's question | `bklruuaj`, `7a5djvsi` | PASS | Both tasks paused before any code: "The issue states no acceptance check". `maku answer <task> "<line>"` wrote the answer under a `## Acceptance check` heading in the issue's body and restarted each task in a new room (`h2tlgebs`, `hwohzcsn`). Issue #134's body had an inline `Acceptance check:` line, which the scoper does not read; only the heading counts. |
| Editable queued notes | `h2tlgebs` | PASS | Two notes queued with `maku post --queue` (refs 8 and 9). Over MCP, `notes edit` on 8 returned `{"ref": 10, "replaced": 8}` and `notes withdraw` on 9 returned `{"withdrawn": 9}`; `notes list` then held only ref 10. The log records `queued_removed` for 8 with `replacedBy: 10`, and for 9. Each note carries the machine-sent label of its client. |
| `maku approve` | `h2tlgebs` | PASS | `maku approve h2tlgebs` printed pull request #133, its head `8b20d95`, the reviewer's verdict and "checks 5 pass", then asked for confirmation. The maintainer confirmed in a terminal at 18:00:43 UTC; the merger App merged that head 11 seconds later. Without a terminal it approves nothing ("a terminal is required to confirm"). |
| **Steer now** from an MCP steer link | `hwohzcsn` | PASS | The MCP `steer` tool returned a ten-minute link that opens the room with the composer filled; it warns that steering makes the sender a prompter, who cannot approve the run's push. The maintainer pressed **Steer now** in their browser while implementer `5wdeebme` ran: event 109 is a `message` with `delivery: steering` addressed to that agent. The same press from a headless browser carrying the maintainer's bearer token was refused (`not_permitted`): only a Web UI session steers. |

## Evening tests {#evening-tests}

Started on purpose in the evening, on factory and broker v0.64.0, mostly against
`Smana/headlamp-crossplane-trace` (headlamp below). Each switch was turned on for its test and
reverted after: the model trial, `classAuthority: repository` and the relaxed `docs-links` policy,
and hardening `mode: enforce`.

### Merge gate, reviewers and models

| Check | Evidence | Result | Notes |
|---|---|---|---|
| `maku/config`, advisory by default | headlamp#137 | PASS | With nothing set, `merge.configCheck` defaults to `advisory`. The status passed on one head and failed on another of the same pull request, and `maku_factory_config_checks_total` counted both. |
| Reviewer refused by its provider is held | task `z23je6sc` | PASS | The reviewers ended `model_unavailable_quota`, and the task's hold count went from 1/6 to 3/6: held and retried, no review round spent. This settles the morning's partial row. |
| Model trial | task `r33mfu3s` (headlamp#144) | PASS | `Factory.spec.evaluation` set to `{controlPercent: 50, treatmentModel: tier-standard, treatmentRoles: [implementer]}`. The task's cohort is `treatment`; its implementer was served `glm-5.3-flashx` (`modelSource: treatment`, OpenCode) and opened headlamp#145 for $0.02. `maku stages --by model` lists ended tasks only, so this one joins once it ends. Reverted. |
| Policy demotion under repository authority | headlamp, class `docs-links` | PASS | Under `classAuthority: repository`, `docs-links` went live. A merged relaxation (`maxModifiedLines` 5 → 10) demoted it to shadow, recording `demotedHash` and `reason: relaxed`. The demotion survived a factory restart; a tightening edit lifted it. Reverted. |
| Policy alerts | VMRule `agent-system/maku` | PASS | `MakuFactoryPolicyDemoted` fired from the demotion above; `MakuFactoryPolicyDivergence` and `MakuFactoryShadowDisagreement` fired from other repositories. All three rules are in that VMRule. |

### Run skills

| Check | Evidence | Result | Notes |
|---|---|---|---|
| **Skills** tab and per-skill outcomes | headlamp's skill | PASS | Offered 62 times, loaded 42 times. All 12 tasks that loaded it merged. |
| Stop and resume a skill | headlamp's skill | PASS | Both are recorded in the skill's history. |
| Recommendations | lessons L-1 to L-3 | PASS | Three lessons produced a "make them a skill" card with a drafted issue. After the skill merged, L-1 to L-3 read "codified". |
| `skill: generate` | headlamp#136, task `63n565gr` | PASS | Led to headlamp#138, which added the `prepare-release-pull-request` skill and merged. The factory's `skill_path` comment asks for a manual merge with `--admin`. |
| SkillSpector scan, lint and `maku/skill-scan` | headlamp#138, head `899164f1` | PASS | `maku/skill-scan` went from pending "scanning" to success "no finding". The factory App posted a "Skill security scan" comment: SkillSpector 2.13.9, highest severity NONE, with a "Lint (informs only)" section. The namespace `maku-skill-scan` carries the deny-all CiliumNetworkPolicy. On the removal pull request #142 the status read "no skill content at head". |
| `skill: remove` | headlamp#141, task `hbthwkj6` | PASS | Finished in 18 s with no run and no model. It opened #142, authored by the merger App, which deletes only that skill and says a human merges it. The refusal path is headlamp#139 (`skill_not_found`). |

### Upkeep routines

| Check | Evidence | Result | Notes |
|---|---|---|---|
| `kb-gaps` routine | task `bnnz2mu6`, runlore-kb#232 | PASS | Started with `maku routine run kb-gaps --repo Smana/runlore-kb`. The first run stopped on its budget, and `maku retry` continued it from the saved branch. It opened runlore-kb#232; the agent reviewer requested a change, then approved. It waits for a maintainer. |
| Routine event triggers (`on:`) | headlamp and cloud-native-ref `doc-drift` bindings | PARTIAL | Both bindings loaded live: `defaultBranchRed` on headlamp's `doc-drift`, `runlore` on cloud-native-ref's. `maku routine list`, `maku routine status` and `/api/routines` show them. Neither fired: no default branch went red, and RunLore's findings through `POST /v1/tasks` never reached a routine (fixed in v0.64.1, not re-proven). |

### Untrusted-input hardening

Hardening `mode: enforce` was set on headlamp only, in room `kxu2tiop`.

| Check | Evidence | Result | Notes |
|---|---|---|---|
| H2: safe-output enforcement | headlamp#150, room `kxu2tiop` | PASS | The applier was on and the run's tokens were read-only; the publisher minted a write token. An `output_requested` of type `pr` was answered `output_applied` and opened #150, authored by `app/ogenki-agents`. Its body carries the **Try it** block (`maku checkout kxu2tiop` and the room link) and an `Agent-Output:` footer. The tracer posted it `untraced_write` (seq 64): fixed in v0.64.1. |
| H3: enforced pushes | room `kxu2tiop`, commit `3e89deb7` | PASS | The agent's `git push` became an `output_requested` of type `push`, answered `output_applied` with commit `3e89deb7`. `maku_factory_hardening_output_seconds_count{type="push"}` read 1. |
| H4: filtered reads | room `kxu2tiop` | PARTIAL | Runs carried `forge-api: deny`, and `api.github.com` left their egress. The broker served `forge_read` through the factory and recorded `input_read`. But the bridge classed the model's `forge_read` calls as `mcp.write`, and the unattended room denied them: seq 28 for the OpenCode implementer (which also rejected the `git push` at seq 27), seq 81 and 93 for the OpenHands reviewer. Fixed in v0.64.1. Withholding was not exercised: every author was a maintainer. |
| H5: readiness | `GET /v1/hardening/readiness` | PARTIAL | Under enforce, headlamp was missing only `drill_stale_or_failed`: no injection drill is configured on this cluster. |

### Defects found, fixed in Maku v0.64.1

| Defect | Seen on | Fix |
|---|---|---|
| A developer's MCP refusal answered with bare text (`no such room`) | `/mcp`, `task zzzzzzzz` | Every refusal is a catalogue block |
| A rail click opened the run view below the fold, with no scroll | room page | The view scrolls into sight |
| CLI-sent notes labelled `machine-sent via roomctl` | `h2tlgebs` | Labelled `machine-sent via maku` |
| The chart refused `cacheRead` in the run controller's prices | `kb-gaps` runs | Accepted: the `kb-gaps` runs had counted about $0.79 against a $0.67 cap while the meter counted $0.18 |
| An approval bound only at the merge call, so reuse never carried | task `z23je6sc` | Bound when the gate reads it |
| The 80 % wrap-up went to the run's log only, and at 110 % in `dn2vmsjt` | triager `7hwd34zm` | Posted to the room, at the first response past 80 % |
| `on: runlore` never fired from `POST /v1/tasks` | cloud-native-ref `doc-drift` | Both intakes dispatch; an undeliverable binding warns |
| A routine's detail read `consumerCount: 0` | `/api/routines/Smana/runlore-kb/kb-gaps` | Counted like the catalogue |
| Skill references and lint flagged versions, annotation keys and repository-root scripts as missing | headlamp#138 | Not reported |
| The divergence gauge kept firing after a repository's file stopped declaring classes | headlamp | The series is dropped |
| The Policies API read `mode: live` for a demoted class | headlamp `docs-links` | Served mode, with `reason: relaxed` |
| `forge_read` classed as a write | `kxu2tiop` seq 28, 81, 93 | Listed as a read |
| Applied pull requests traced as `untraced_write` | `kxu2tiop` seq 64 | Traced with the **Try it** block |

## Re-checks on v0.64.1 {#re-checks-on-v0641}

Checked on 2026-12-19 around 00:05 local time, once all five Maku deployments (factory, broker,
run controller, egress proxy, Slack App) served v0.64.1, with the cache-read prices live.

| Check | Evidence | Result | Notes |
|---|---|---|---|
| Readable MCP refusals | `POST /mcp`, `tools/call task {"task":"zzzzzzzz"}` | PASS | `isError: true`, `structuredContent: {code: task_not_found, state: refused}`. The user block reads "**Maku could not find that task.** Check the issue number, pull request number, or task id. Next: ask what is waiting on you, or pass the full task id." The assistant block reads "Never guess a task id: call inbox to find the task, or ask the developer which one they mean." This settles the morning's partial row. |
| Machine-sent label | room `kxu2tiop`, seq 116 | PASS | `maku post kxu2tiop "…"` was stored wrapped in "⟦machine-sent via maku: a client wrote this on a human's token⟧ … ⟦end of machine-sent text⟧", and the room header's "Last:" line shows it. |
| Rail click | room `kxu2tiop`, `#run=atmyhf62` | PASS | At 1280×800, clicking the implementer's rail node scrolled the page from 0 to 124 px, put the run view in sight (its top at 502 px) and moved focus to the **All runs** button. |

Approval reuse, the wrap-up note in the room and `on: runlore` through `POST /v1/tasks` are fixed in
v0.64.1 and await a live occurrence: each needs a natural event.

## Not covered

- `defaultBranchRed` firing: no default branch went red.
- `no_change` after a skill load: no run produced one.
- Vouched stops: none happened.
- The DeepSeek preset: no key.
- RunLore's verification of a recall (tracked in runlore#643).
- The laptop quickstart on fresh laptops: it needs outside users.
- A promotion lifting a demotion on a repository that holds its own policies: not designed yet.
- Approval reuse carrying an approval, `on: runlore` through the factory's API and the wrap-up note
  in the room: fixed in v0.64.1, awaiting a live occurrence.
- The tool-gateway guardrails and call rate.
