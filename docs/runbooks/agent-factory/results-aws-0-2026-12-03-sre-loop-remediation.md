# Live results — `aws-0`, 2026-12-03: self-improving SRE loop, remediation leg (Maku `v0.59.0`, RunLore `0.20.0`)

> Companion: [the gap leg](results-aws-0-2026-12-03-sre-loop-gap.md).
> Design: Maku's spec `2026-12-02-self-improving-sre-loop-design.md` (revision 5), slice 3.
> Summarised on the public Use cases page: <https://maku.build/docs/use-cases/self-improving-sre-loop/>.

**Verdict: PARTIAL.** Alert to RunLore, RunLore to a Maku proposal, `factory/publish` to an agent-authored fix PR, merge, and recovery all happened live. RunLore's verification never started, so there is no `kb-entries` entry and no recall step. The leg stops at "fixed", not at "learned".

## Scope & cluster state

- **Cluster:** `aws-0` (EKS `eu-west-3`, VictoriaMetrics, Flux, Crossplane `App` composites).
- **Versions:** Maku factory `v0.59.0` (`glm-5.3` runs), RunLore `ghcr.io/smana/runlore:0.20.0`.
- **Target:** `apps/image-gallery`, alert `ImageGalleryUnavailable` (`severity: critical`), fault: a non-existent image tag in `Smana/cloud-native-ref` `apps/platform/image-gallery/app.yaml`.
- **Runbook rules:** the owner delegated `factory/publish` on RunLore's proposal and the seed and restore steps; the controller merged with `--admin` on green.

---

## Proof matrix

| # | Step | Result | Evidence |
|---|---|---|---|
| 0 | Baseline | — | 00:06Z: `deploy/image-gallery` 2/2, `kustomization/apps` Ready; `runlore_recall_hits_total` no series; `runlore_recall_rejections_total{reason="rerank_no_signal"}` = 1. An older proposal, `cloud-native-ref#2871` (2026-11-18), still open |
| 1 | Seed, attempt 1 (broken tag only) | **FAIL** (seed design) | `cloud-native-ref#2984` (tag `2.99.99-does-not-exist`, merged 00:11:24Z). With 2 replicas and `RollingUpdate` 25 %/25 %, `maxUnavailable` rounds to 0: the old ReplicaSet kept serving 2/2, the alert never fired. Restored by `cloud-native-ref#2985` (00:16:08Z) |
| 2 | Seed, attempt 2 (broken tag + `deploymentStrategy: Recreate`) | **PASS** | `cloud-native-ref#2986`, merged 00:21:58Z; 00:22:06Z both pods `ImagePullBackOff`, 0/2 available |
| 3 | Alert → RunLore | **PASS** | 00:25:20Z `runlore-0` `incident ImageGalleryUnavailable critical investigate=true` (a recall near-miss on an old, unrelated Secrets Manager entry); 00:25:29Z `ImageGalleryUnavailable` firing |
| 4 | RunLore's diagnosis | **PASS** | 00:28:52Z `investigation complete`, confidence **0.9**, 1 root cause: the `App`'s `spec.image.tag` points to the non-existent `2.99.99-does-not-exist`; suggested fix: restore `2.0.0` in Git |
| 5 | Maku proposal | **PASS** | 00:28:53Z task `bnxi2unn` (template `investigate`, source `api:runlore`, trust `untrusted`) and stub issue **`cloud-native-ref#2987`** (`factory/proposed`), a new issue, not folded into #2871. Triager `34vf4i5o` handed off at 00:31:17Z: "App main image tag points to a non-existent release, so no replica can start"; checks: tag `2.0.0`, no `deploymentStrategy` |
| 6 | Human `factory/publish` | **PASS** | 00:33:33Z on #2987 → fix issue **`cloud-native-ref#2988`** (00:34Z), fix task `zy5b7ona` (pair/standard, class `review`), charged to the maintainer |
| 7 | Agent-authored fix PR | **PASS** | 00:42:27Z **`cloud-native-ref#2989`**, author `ogenki-agents[bot]`, implementer `iy4vus4m`: tag back to `2.0.0` and the `deploymentStrategy` line removed; the resulting file is byte-identical to pre-drill main (blob `09115922`). CI green (12 passed, 2 skipped); reviewer `ehdqm7e4` approved 00:57:32Z |
| 8 | Merge | **PASS** | 00:58:07Z merged by the controller (`--admin`, green). Factory decision at 00:58:27Z, head `e9eadda0`: verdict `human`, reason `no_policy_matched` (class `review` is unarmed), Dual agree; task `Done / merged`. #2988 closed |
| 9 | Recovery | **PASS** | 00:58:46Z image-gallery 2/2 on `2.0.0`, `RollingUpdate`; 01:00:02Z alert resolved. Firing to resolved: ~34.5 min; the human `factory/publish` came 4 min 40 s after the proposal issue was filed |
| 10 | RunLore verification | **FAIL** | Nothing by 01:28Z (merge + 30 min soak) or 01:31Z; no `factory webhook: fix merge seen` line. The broker's `webhooks:` list only `slack-app`, and no class sets `monitor.verification`. Filed as [Smana/maku#886](https://github.com/Smana/maku/issues/886) |
| 11 | `kb-entries` entry and decision | **NOT RUN** | RunLore's `factory.curation` holds the entry until the fix is verified (or 7 days pass), so no `runlore/kb-*` PR and no `kb-entries` decision |
| 12 | Repeat and instant recall | **NOT RUN** | No entry to recall; repeating the outage would have proven nothing. `runlore_recall_hits_total` still had no series |

---

## Disclosed cluster changes and their reverts

| Change | When | Reverted |
|---|---|---|
| Broken tag (`cloud-native-ref#2984`) | 00:11Z | `cloud-native-ref#2985`, 00:16Z |
| Broken tag + `deploymentStrategy: Recreate` (`cloud-native-ref#2986`) | 00:21Z | The agent's own fix, `cloud-native-ref#2989`, 00:58Z: the file is byte-identical to pre-drill main, so no extra restore PR was needed |

Final check (2026-12-03 ~02:02Z): image-gallery 2/2 on `2.0.0`, default `RollingUpdate`, no `deploymentStrategy` on the `App`, no `crossplane.io/paused`, `kustomization/apps` Ready, `ALERTS{alertname="ImageGalleryUnavailable"}` empty.

---

## Findings

1. **Verification is not wired** — [Smana/maku#886](https://github.com/Smana/maku/issues/886). RunLore never receives `room.merged` (no webhook subscriber), and no merge-policy class declares `monitor.verification.within`, although `internalPrincipals[runlore].verification: true` is set. Without verification there is no KB entry, so this leg cannot reach the recall step.
2. **Task and room ids collide across incidents** — [Smana/maku#885](https://github.com/Smana/maku/issues/885). The `investigate` task `bnxi2unn` and triager run `34vf4i5o` are the same ids as the 2026-11-09 (#2798) and 2026-11-18 (#2871) incidents, and `maku status` still showed November's header. The issue and Task for #2987 were correct.
3. **A broken tag alone cannot make a 2-replica `RollingUpdate` unavailable.** The drill needs `Recreate`; the triager's check required removing it, so the agent's fix restored main exactly.
4. **The fix class decided `human`.** Class `review` is not armed for `cloud-native-ref`, so the merge stayed a human act, as intended.
