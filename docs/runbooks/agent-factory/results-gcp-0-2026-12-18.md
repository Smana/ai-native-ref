# Maku live evidence on gcp-0 — 2026-12-18

What the reference install showed on 2026-12-18, read from the broker after the runs had finished.
The broker and the factory served Maku v0.64.0 when the evidence was read. The runs themselves ran
earlier that day: the triager on factory v0.62.0, the headlamp task's last reviewer on v0.63.0.
Every row was read through the broker's API, its `/mcp` endpoint, the Web UI, or the pull request on
GitHub, using a maintainer's token. Nothing was started for this record, so it proves only what
the day's real work exercised.

Results: **PASS** 7, **PARTIAL** 2.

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

## Not covered

`maku approve`, the 80 % spend warning, editable queued notes, **Steer now**, Projects, approval
reuse and `maku/config`, routine event triggers (no routine binds `on:`), policy demotions, and the
DeepSeek preset. None of the day's work exercised them.
