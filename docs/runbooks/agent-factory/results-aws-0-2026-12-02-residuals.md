# Live validation results: aws-0, 2026-12-02 residuals (Maku `v0.59.0-rc.3`)

This is the second pass of 2026-12-02. It covers the status-page rows still marked `shipped` after
[results-aws-0-2026-12-02.md](results-aws-0-2026-12-02.md). The cluster and versions are the
same: Maku `v0.59.0-rc.3`, ai-native-ref `v4.1.23`, Slack `transport: events`.

## Proof matrix

| Capability | Result | Evidence |
|---|---|---|
| **Auto-rebase on a conflicting agent PR** | **PASS** | Issue #706 → task `dpjz7hpj` → agent PR #707. Human PR #708, editing the same lines, merged first (`28de3c4b`, 20:09:26Z), so #707 conflicted. On the maintainer's approval the factory hit the merge conflict and started a rebase run, `cfgzzcjy` (`trigger: ci`, `fixRuns` 0 → 1). The branch was rebased onto `main` (0 behind, 1 ahead; head `51ac33d` → `fca22ee1`), and reviewer `bu7cprtx` re-approved. The maintainer approved the new head (exact-head rule), and `ogenki-agent-merger` merged it (`b41aa9a4`, 20:32:14Z). |
| **Unified needs list** | **PASS** (CLI header fixed) | `GET /api/needs`, the MCP `inbox` tool, and the Web UI room list and room panel all listed the same `recovery`/`failed` need for room `g6cqu3ce`. `maku needs` printed "nothing needs you", because it filters by the cursor stored by the previous call. The header now names the cursor: [maku#875](https://github.com/Smana/maku/pull/875). |
| **Return (resume) brief** | **PASS** | `GET /api/rooms/g6cqu3ce/brief` returned `brief/v1`: asked, blocked-on, next, links, cursor `seq:610`. `?since=seq:500` added the "changed since" milestones. Also checked on room `hl6bufng`. |
| **`maku why`** | **PASS** | `maku why g6cqu3ce` printed the escalation (`budget-task`), what to do, the last run, the PR and the room. |
| **New task repository picker** | **PASS** | The Web UI **New task** opens a text box, a repository picker (Auto plus the 5 onboarded repositories) and **Plan**. The mixed `Smana/` and `smana/` spelling is [maku#877](https://github.com/Smana/maku/issues/877). |
| **Merge-policy bindings editor** | **PASS** (backtest defect) | `/policies/Smana/ai-native-ref` renders the bindings with Live/Shadow/Off. **Check the bindings** → `POST …/preview`. **Backtest the last 30 days** → `POST …/backtest`. With no edit, the backtest reported 22 of 35 changed: [maku#876](https://github.com/Smana/maku/issues/876). |
| **Signed Slack filing** | **PASS** | Room `pktqw627` (#711): broker `chat action … action=task … signed=true result=filed` (20:30:52Z). |
| **Push approval** | **PASS on the room page; Slack signed path not shown** | Room `pktqw627` had `approvals.overrides: {forge.push: human}`. Implementer `w7pi3rdw` requested approval `01M8W7GE0CQHECDEYHW0QJ48K0` for `git push origin agent/pktqw627` (20:35:32Z). It was decided `approved` (20:36:06Z) and the run pushed. The broker logged a room-page act (`human act … act=decide … clientSeq 1`), not a `chat action … decide … signed=true`. |

## Findings

1. **The "Try it" PR footer** appears only when a repository has `enforceOutputs`: the H2 safe-output applier writes it (`internal/factory/applier/facts.go`). PRs on aws-0 don't carry it. The docs were corrected in [maku#874](https://github.com/Smana/maku/pull/874).
2. **The default harness** is OpenHands in code (`DefaultHarness()`). aws-0 runs OpenCode because its `Factory` sets `defaults.harness: opencode`.
3. **Planner:** in 13 live plans of the same request, `issues[].class` was never omitted. One plan failed the gap-marker check twice, retry included. Both refusal messages are clarified in [maku#871](https://github.com/Smana/maku/pull/871) and [maku#873](https://github.com/Smana/maku/pull/873).
4. **A broad Slack request** ("improve the runbooks README") made the implementer exceed its run budget (#709, `budget-run`; 1.72 M tokens against a 1.18 M share of the confirmed $2). It was closed as not planned.

## Disclosed changes

- Room `oqw3kl6n` (#709, closed) and room `pktqw627` (#711) were given `spec.approvals.overrides: {forge.push: human}` for the push-approval drill.
- Drill PRs #706/#707/#708 landed a one-line pointer to the status page in `results-aws-0-2026-12-02.md`.
