# Live results — `aws-0`, 2026-12-02/03: self-improving SRE loop, gap leg (Maku `v0.59.0`, RunLore `0.20.0`)

[maku.build/docs/use-cases/self-improving-sre-loop](https://maku.build/docs/use-cases/self-improving-sre-loop/)

> Companion: [the remediation leg](results-aws-0-2026-12-03-sre-loop-remediation.md).
> Design: Maku's spec `2026-12-02-self-improving-sre-loop-design.md` (revision 5), slice 1 (gap leg v1) and slice 2 (the `kb-gaps` routine's first live run).

**Verdict: PARTIAL.** RunLore filed a knowledge gap, a Maku agent drafted the entry, a maintainer reviewed and merged it, and RunLore's instant recall matched that entry on the next occurrence. Verify then rejected the recall, so the spec's success criterion ("instant recall, not rejected by verify") is **not** met. The loop is not proven closed.

## Scope & cluster state

- **Cluster:** `aws-0` (EKS `eu-west-3`, VictoriaMetrics, Flux, Crossplane `App` composites for the demo apps).
- **Versions:** Maku factory `v0.59.0` (`glm-5.3` runs), RunLore `ghcr.io/smana/runlore:0.20.0` (`statefulset/runlore`, pod `runlore-0`), knowledge base `Smana/runlore-kb`.
- **Target:** `apps/podinfo`, alert `PodinfoUnavailable` (`severity: critical`). The plan's first target, `apps/image-gallery`, was dropped because the existing gap #194 could re-file on its own (ledger ruling 7).
- **Runbook rules:** the owner delegated the night's owner steps (release tags, seed and restore, reviewing and merging the drafted entry). The controller merged with `--admin` on green.

---

## Proof matrix

| # | Step | Result | Evidence |
|---|---|---|---|
| 1 | `CONTRIBUTING.md` on runlore-kb (one Playbook per gap, `resource: <namespace/name>`, `Refs #<gap>`) | **PASS** | `Smana/runlore-kb#212`; `validate` (lore `v0.20.0` `validate-kb`, exit 0) and `leak-scan` green. `contributing.md` is in RunLore's `reservedBundleFiles`, so it is not indexed as an entry |
| 2 | Drill setting: `recurrence_threshold: 1` | **PASS** (disclosed, reverted) | `Smana/cloud-native-ref#2980`, merged 2026-12-02 21:19:07Z, `runlore-0` restarted ~21:19Z. `lore curate -dry-run` beforehand: ledger 287 events, 4 collateral gaps predicted |
| 3 | Seed the fault | **PASS** (third attempt) | Scaling alone was undone by Crossplane (21:22Z); the owner's seed at 21:28:02Z held: `kustomization/apps` suspended, `App podinfo` annotated `crossplane.io/paused=true`, Deployment scaled to 0. `PodinfoUnavailable` firing 21:34:28Z |
| 4 | RunLore files the gap | **PASS** | Investigation complete 21:40:28Z, confidence 0.65 (unresolved). Curate apply 21:40:19Z filed collateral gaps #213–#216; gap **`Smana/runlore-kb#217`** `knowledge-gap: apps/podinfo` at 21:41:28Z (author `runlore[bot]`). Restored 21:41–21:43Z |
| 5 | Label intake (`factory/ready`) | **PARTIAL** | First task `xv7faftu` (00:05:58Z) escalated at 00:06:00Z, reason `needs_author`: the scoper asked "The issue states no acceptance check. Which command or observation proves it is done?" (RunLore's gap body states none). The controller added an acceptance check and the `CONTRIBUTING.md` line to #217 and relabelled; task **`u6gtjyur`** created 00:07:58Z, trust `untrusted` |
| 6 | The agent drafts the entry | **PASS** | Implementer `bnyh35oy` 00:08:07–00:11:45Z ($0.24, 635,653 tokens). PR **`Smana/runlore-kb#218`**, author `ogenki-agents[bot]`, one file `apps-podinfo-playbook.md` (`type: Playbook`, `resource: apps/podinfo`). `validate` and `leak-scan` green. Agent reviewer `wfoodj6g` approved at 00:13:20Z ($0.05) |
| 7 | Shadow merge decision | **PASS** | 00:13:42Z factory log `merge decision` head `a95dea46`, verdict `shadow`, reason `shadow_would_arm`, class `docs` (rows: 1 of 5 files, 83 of 100 lines). Comment: "Policy `docs` would have merged this. It is in shadow here." |
| 8 | Human review | **PASS** | 00:15:50Z maintainer **requested changes**: the draft named a non-existent alert (`PodinfoNoAvailableReplica`, live name `PodinfoUnavailable`), led with a fixed false positive instead of genuine zero-replica causes, and wrote `Fixes #217` against `CONTRIBUTING.md`'s `Refs`. Revision run `5bcnrbbz` 00:16–00:22Z ($0.25) pushed `55b58470`, applying all three. Approved 00:23:02Z |
| 9 | Merge | **PARTIAL** | The factory did not act on the approval of the revised head: no reviewer run, no merge decision for `55b58470`, no log line for `u6gtjyur` on either replica between 00:16:16Z and 00:37:24Z. Merged by the controller with `--admin` at **00:37:20Z** (merge `9a30589c`). Filed as [Smana/maku#887](https://github.com/Smana/maku/issues/887). Task total: **$0.54**, 1.3 M tokens; gap to merge ~56 min (labelled to merge ~31 min). #217 stays open (`Refs`), as `CONTRIBUTING.md` asks |
| 10 | KB sync | **PASS** | `runlore-0` `catalog synced` entries=28 (was 27) at 00:40:09Z |
| 11 | Recall, run 1 | **NOT RUN** | Seed without the Flux suspend: Flux's server-side apply stripped `crossplane.io/paused` in ~60 s, Crossplane restored the Deployment, the alert stayed `pending` (00:40–00:42Z) |
| 12 | Recall, run 2 | **FAIL** | Seed 01:33:08Z (Flux suspended). Incident 01:39:28Z. `recall near-miss` named an unrelated entry (`flux-bootstrap-externalartifact-dependency-cascade.md`); no instant recall; investigation 0.55 at 01:42:11Z. `runlore_recall_rejections_total{reason="rerank_no_signal"}` 1 → 2. **Cause:** the `PodinfoUnavailable` rule (`absent(... > 0)`) carried no `namespace`/`deployment` labels, so RunLore could not tie the incident to `apps/podinfo` |
| 13 | Alert labels fixed | **PASS** | `Smana/cloud-native-ref#2990` (merged 01:48:17Z, `208602a6`): static labels `namespace: apps`, `deployment: podinfo` on the rule; live VMRule verified |
| 14 | Recall, run 3 | **PARTIAL** | Seed 01:49:57Z. Incident 01:56:08Z with `namespace="apps"`. 01:56:11Z `recall reranker decision` match=true, entry `apps-podinfo-playbook.md`, **0.98**; 01:56:11Z `instant recall (catalog hit; skipping the loop)` entry `apps-podinfo-playbook.md`, confidence **0.90**. 01:56:32Z `verify: rejected root cause`: a transient terminating pod's readiness-503 event contradicted it, and no tool reads a paused Crossplane `App` or a suspended Flux object. Full investigation 0.55 at 02:00:25Z. `runlore_recall_hits_total{result="rejected"}` = 1; no `verified` or `downgraded`. Filed as [Smana/runlore#643](https://github.com/Smana/runlore/issues/643) |

### The `kb-gaps` routine's first live run

| Step | Result | Evidence |
|---|---|---|
| Manual run on runlore-kb | **PASS** | Task **`mqbgvsvr`** created 00:06:18Z, key `routine:Smana/runlore-kb:kb-gaps:manual:…`, finding ids `resource:observability/victoria-metrics-k8s-stack-grafana`, `issue:172` (the oldest open gap) |
| Untrusted, trust recorded | **PASS** | `spec.source.trust: untrusted`; `status.inputTrust` `min: none`, sources `default_branch=merged`, `factory=merged`, `runlore=none` (the fix from the routine's final review works live) |
| Entry PR | **PARTIAL** | PR **`Smana/runlore-kb#219`** (author `ogenki-agents[bot]`) added one Playbook; then the implementer `hypyj2eu` ran out of budget ($0.62 of the routine's confirmed $2.00, 1.8 M tokens, 8 min). Task escalated `budget-run`, step-up to `careful` offered, not run. PR still open |

---

## Disclosed cluster changes and their reverts

| Change | When | Reverted |
|---|---|---|
| `config.curate.recurrence_threshold: 1` (`cloud-native-ref#2980`) | 2026-12-02 21:19Z | Reverted by `Smana/cloud-native-ref#2991` (2026-12-03), back to the chart default |
| `flux suspend kustomization apps` + `crossplane.io/paused=true` on `App podinfo` + scale to 0 (seeds at 21:28Z, 00:40Z, 01:33Z, 01:49Z) | each seed | Each restored in the same step: annotation removed, scaled to 1, `apps` resumed |
| `PodinfoUnavailable` labels (`cloud-native-ref#2990`) | 01:48Z | Kept: a correct fix, not a drill setting |
| Collateral gaps `runlore-kb#213`–`#216` (agent-traces-collector, rooms-oauth2-proxy, flux-sources, room-broker) | 21:40Z | Left open for the owner's triage |

Final check (2026-12-03 ~02:02Z): podinfo 1/1, image-gallery 2/2 on `2.0.0` with the default `RollingUpdate`, `kustomization/apps` not suspended and Ready, no `crossplane.io/paused` on either `App`, and VictoriaMetrics `ALERTS{alertname=~"PodinfoUnavailable|ImageGalleryUnavailable"}` empty.

---

## Findings

1. **The factory does not act on an approval after a human-requested revision** — [Smana/maku#887](https://github.com/Smana/maku/issues/887). The revised head got no reviewer run and no merge decision; the merge needed `--admin`, so no decision row exists for the merged head.
2. **Verify rejects a correct instant recall** when the cause is a paused Crossplane `App` or a suspended Flux object — [Smana/runlore#643](https://github.com/Smana/runlore/issues/643). The recall itself worked (reranker 0.98, recall 0.90).
3. **An alert without workload labels cannot be recalled by resource.** `absent()`-style rules need static `namespace`/`deployment` labels; fixed for podinfo in `cloud-native-ref#2990`. Other `absent()` rules are worth the same check.
4. **RunLore's gap issue has no acceptance check**, so label intake escalates `needs_author` on the first try. v1 needs the maintainer to add one before labelling.
5. **RunLore re-files closed gaps** and GitOps-sourced incidents never count as resolved — [Smana/runlore#642](https://github.com/Smana/runlore/issues/642). The drill kept #217 open with `Refs`.
6. **The first draft needed a human.** It named a non-existent alert and led with the wrong cause; the agent reviewer approved it. Human review of drafted knowledge is required, not optional.
7. **`kb-gaps` skip set misses API-path tasks (not filed).** The probe skips a gap by resource across routine tasks and label-intake tasks (source kind `issue`) only; a task filed for the same gap through the API (`maku handoff`, `POST /v1/runs`) is not seen, nor is an entry PR a human opened.
8. **`kb-gaps` routine trust is recorded correctly** (a pass): `untrusted`, `inputTrust.min: none`, `runlore=none`.
9. **Seeding a composed app needs three holds.** Scaling alone is undone by Crossplane, and the `crossplane.io/paused` annotation alone is stripped by Flux's server-side apply; the seed needs the Flux suspend as well.

### Side drill: `runtime.size` and the `maven`/`node` profiles

On `Smana/maku-agent-ready-demo#1` (task `chgmrijk`, PR #2): `runtime.size: medium` was **proven** (4 CPU / 8 Gi limits on the run pod), and the `node` profile allowed `nodejs.org:443` at the proxy. The Java install was **blocked**: `mise-java.jdx.dev` is not on the tool-install allow-list, so the agent checks failed before npm or Maven ran. [Smana/maku#884](https://github.com/Smana/maku/pull/884) proposes the fix (an install-only host for the `maven` profile); not merged, owner review.
