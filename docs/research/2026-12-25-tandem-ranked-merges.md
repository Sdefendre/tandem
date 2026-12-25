# Tandem performance patches on main

Verified 2026-12-25T02:31:47 UTC against [`62b659b728`](https://github.com/Sdefendre/tandem/commit/62b659b7285b6e532343a9cfa15b8f8dafa17eb4). All seven merges are ancestors of this commit. Every merge changed exactly the files listed in its PR, and those files matched the reviewed branch byte for byte.

[Independent local runs and initial ranking](2026-12-25-tandem-independent-ci.md) · [Original measurements](2026-12-25-tandem-cost-review.md) · Machine-readable verification: `dist/review/results/ranked-merges.json` (local gitignored artifact)

## Checks in merge order

Local counts exclude 12 opt-in tests skipped per run. Local debug builds, tests, bundles and signature checks passed. Each GitHub link opens the Swift build, test and debug bundle run for the indicated commit.

| Rank | Patch and PR | Local passes | PR check | Merge | Main check |
|---:|---|---:|---|---|---|
| 1 | 6 · [Change reports #58](https://github.com/Sdefendre/tandem/pull/58) | 389 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51705765300) | [`a9ed25973`](https://github.com/Sdefendre/tandem/commit/a9ed25973cfce85628d50308d92d779106a0786d) | [Pass on attempt 2](https://github.com/Sdefendre/tandem/actions/runs/51706312407) |
| 2 | 1 · [Live frame selection #59](https://github.com/Sdefendre/tandem/pull/59) | 389 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51706369294) | [`1b186a8ee`](https://github.com/Sdefendre/tandem/commit/1b186a8ee040d867df78bae495c58057ee90edfd) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51706748955) |
| 3 | 3 · [Internal window snapshots #61](https://github.com/Sdefendre/tandem/pull/61) | 390 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51706968933) | [`de3f3135c`](https://github.com/Sdefendre/tandem/commit/de3f3135cf814f5308bef9d78e7955cf2c0b5119) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51707715190) |
| 4 | 7 · [Numbered spelling #63](https://github.com/Sdefendre/tandem/pull/63) | 391 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51707767499) | [`f5b20d7c0`](https://github.com/Sdefendre/tandem/commit/f5b20d7c0120e5fa3b10ae35ca59af37e72f72bf) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51708131100) |
| 5 | 2 · [Restricted routing #64](https://github.com/Sdefendre/tandem/pull/64) | 393 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51708184755) | [`a6690ddf7`](https://github.com/Sdefendre/tandem/commit/a6690ddf725c690f466edf5c007f5869b873d2e0) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51708679133) |
| 6 | 5 · [Planner payload #65](https://github.com/Sdefendre/tandem/pull/65) | 395 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51708701056) | [`20dd068ee`](https://github.com/Sdefendre/tandem/commit/20dd068eea85477520b3d5dc891963eee31ba677) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51709029574) |
| 7 | 4 · [Choice hints #66](https://github.com/Sdefendre/tandem/pull/66) | 396 | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51709047820) | [`62b659b72`](https://github.com/Sdefendre/tandem/commit/62b659b7285b6e532343a9cfa15b8f8dafa17eb4) | [Pass](https://github.com/Sdefendre/tandem/actions/runs/51709509060) |

Codex completed review of all seven PR heads with no findings. No unresolved review threads remained at verification. Cursor Bugbot reported its usage limit, so these results exclude Bugbot coverage.

## Impact and remaining risk

These figures come from synthetic workloads. They do not establish production latency, provider usage or dollar savings. The order follows the initial ranking. Two patches narrowed as other work landed. Main already omitted the menu traversal when #61 opened. The spelling patch in #63 preserves the index from #56 and adds a fast path for a single numbered word. The earlier menu and long-phrase improvements are excluded here.

| Change | Measured effect | Residual risk |
|---|---|---|
| Change reports | Large edits needed 15 description redactions for 159 changed fields, down from 795. | Medium. Duplicate labels and partial reads can affect the repeat guard. |
| Live frame selection | 96 selected changes avoided 96 discarded JPEG encodes. The approved capture still gets encoded. | Low to medium. Verify fresh masks, cancellation and window changes. |
| Internal window snapshots | The 160-node fixture avoided 23,503 bytes of internal text. Inspections kept the text. | Medium. Check masking, element IDs and truncation on a real inspection. |
| Numbered spelling | For one numbered word against 96 labels, CPU fell from 0.512 to 0.420 ms. All 1,250 comparisons matched. | Low. Preserve ambiguity, numeric boundaries and leading zeroes. |
| Restricted routing | Unusable classifier requests fell from three to zero in a restricted profile. Both eligible decisions and all fallback planner calls remained. | Low to medium. Recheck valid paraphrases when enabled commands change. |
| Planner payload | A 256 KiB image fixture saved 5,463 wire bytes. The decoded image matched exactly. | Low. Keep schemas scoped to a planner and redact every request. |
| Choice hints | The second ordinal required zero of the previous 40 geometry callbacks. Showing the prompt still required all 40. | Low. Check numeric ordering, label masking and stale windows. |

## CI follow-up

The [first main run for #58](https://github.com/Sdefendre/tandem/actions/runs/51706312407/attempts/1) failed in `cancellationWakesTheModalLoopAndDeniesALateApprove()`. The same commit passed on rerun. [#62](https://github.com/Sdefendre/tandem/pull/62) subsequently moved worker startup outside the timed modal loop. The seven performance PRs left that test and its assertions intact.

No install, deployment, live provider call or physical voice session was performed. The skipped cases cover opt-in speech, real desktop windows, note creation and approval workflows.
