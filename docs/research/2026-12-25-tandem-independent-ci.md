# Tandem independent Swift checks and review order

Base `1642400dbcbc652af6c834b0c05f92ca502d4196` · macOS 27.4 arm64 · Apple M4 Pro · Apple Swift 6.4.4 · 25 December 2026 UTC

**All seven patches passed the local Swift workflow in isolation.** Six passed on their first run. Patch 3 passed after a timing failure in an unchanged redaction test. No source changes or threshold changes were needed. The work stayed local.

## Recommended review order

I weighted the amount of work removed, how often the affected path can run, how directly the fixtures support the claim and what could go wrong. Actual feature use and provider charges are unknown. The performance figures come from the [earlier controlled fixtures](2026-12-25-tandem-cost-review.md). The independent runs below establish correctness against the local workflow. Build duration is sensitive to other jobs on this Mac.

| Priority | Patch | Likely impact | Regression risk and review focus |
|---:|---|---|---|
| 1 | 6 · Change reports | High for large edits. With 159 changed fields the report needed 15 full-string redactions instead of 795. CPU fell from 20.72 to 0.80 ms. Equal snapshots improved too. Single edits showed little consistent gain. | Medium. Incorrect matching could misreport action outcomes. Review repeated labels, partial reads, mask boundaries and the unchanged result that feeds the repeat guard. All 400 earlier fixture pairs agreed. |
| 2 | 1 · Live frame selection | High during active live vision. Removed 96 unused JPEG encodes over 96 selected frames. CPU per selected frame went from 2.95 to 0.18 ms. The ordinary capture path still encodes the reviewed image. | Low to medium. Confirm cancellation, window replacement, fresh capture, masking and approval on a disposable window. An unused conversion can no longer stop the stream. |
| 3 | 3 · Window trees | Potentially high on a menu-heavy cache miss. Removed 442 synthetic Accessibility reader calls. Avoided 23,503 bytes of internal text formatting in the 160-node fixture. Full inspections kept the text. Real macOS latency remains unknown. | Medium. Validate in-window menu targets, inspection output, masking and selection across repeated snapshots. |
| 4 | 7 · Spelling | Moderate for longer dictation. The 108-character workload fell from 2.85 to 0.83 ms CPU. One-word lookups still scan directly. | Low. Check ambiguous names, leading zeroes and numeric boundaries. All 250 earlier spelling cases agreed. |
| 5 | 2 · Restricted routing | High for a narrow configuration. Three unusable stub decisions fell to zero. Both eligible requests and all three planner fallbacks remained. No savings expected for unrestricted profiles. | Low to medium. An eligibility rule could reject a valid paraphrase. Verify newly visible controls and allowed tools when classifier choices change. |
| 6 | 5 · Planner payload | Modest per request. A 256 KiB binary fixture saved 5,463 wire bytes (1.51%). Reusing schemas avoids repeated construction. There is no demonstrated token saving. | Low. Preserve per-planner tool scoping, exact decoded data URLs and redaction in both request modes. |
| 7 | 4 · Choice hints | Narrow. An explicit second choice skipped 40 geometry callbacks. A displayed prompt still made 40 calls. Actual OS round trips vary. | Low. Check literal and numbered labels, masked prompts, ordering and stale windows. |

If restricted profiles with Gemini Decision 2 are common, prioritize patch 2 for provider cost review. It is the only patch demonstrated to avoid a potential paid request. The one-second decision timeout is a configured limit. The measured saving in production is unknown. No paid model calls were made.

## Execution evidence

| Patch | Build | Tests | Passed | Skipped | Bundle | Signature |
|---|---:|---:|---:|---:|---:|---|
| 1 · Live selection | 33.7 s | 40.6 s | 370 | 12 | 6.6 s | Pass |
| 2 · Restricted routing | 32.0 s | 57.8 s | 372 | 12 | 6.7 s | Pass |
| 3 · Window trees | 90.1 s | 19.3 s | 371 | 12 | 14.0 s | Pass |
| 4 · Choice hints | 137.0 s | 130.1 s | 371 | 12 | 12.2 s | Pass |
| 5 · Planner payload | 63.4 s | 42.8 s | 372 | 12 | 5.3 s | Pass |
| 6 · Change reports | 40.9 s | 53.8 s | 373 | 12 | 6.6 s | Pass |
| 7 · Spelling | 43.2 s | 43.4 s | 371 | 12 | 6.8 s | Pass |

All seven builds and bundles passed. The final suites recorded 2,600 passes across seven runs, including repeated coverage of shared tests. The same 12 opt-in functions were skipped per patch. Timings include SwiftPM setup. Patch 3 shows its successful full rerun.

| Patch | New or revised test functions verified |
|---|---|
| 1 | `queuedChangesKeepOnlyTheNewestSelection` |
| 2 | `restrictedTargetsSkipImpossibleDecisionsButAllowResolvableOnes`, `blockedLaunchDoesNotScanAppsOrReplaceHistory` |
| 3 | `localTreesSkipRenderingWithoutChangingMaskingOrTargets` |
| 4 | `onlyPromptedChoicesNeedGeometryAndTheirLabelsStayMasked` |
| 5 | `imagePayloadPreservesBytesWithoutEscapingBase64Slashes`, `toolSchemasStayScopedAcrossTurnsAndPlanners` |
| 6 | `cappedReportsCountEveryChangeButQuoteOnlyDisplayedValues`, `identicalPartialAndUnknownSnapshotsStillReportUncertainty`, `uniqueValuesMatchAcrossReorderingButDuplicateValuesRemainAmbiguous` |
| 7 | `repeatedSpellingLookupsKeepNumericComponentsAndAmbiguity` |

The counts refer to Swift Testing functions. Parameterized cases count once per function. Machine-readable results (`dist/review/results/independent-ci.json`, local gitignored artifact) include patch and application hashes, per-step exit codes, elapsed time, skip names, revised tests and any log reconciliation. No individual user inputs or credentials are included.

**Patch 3 timing check.** In the first run, one of three scans in `siblingScanningIsLinearAndFast` took 1.249 seconds against a 500 ms per-scan limit. The other suites passed and the debug bundle verified. The test calls `SecretRedactor.coverAsync` directly on synthetic boxes. This path bypasses the patched tree code, and both the redactor and the timing test match the pinned source. The whole timing test took 166 ms alone and 220 ms in the subsequent full run with the original flags. All three suites then passed. Scheduling contention is plausible and remains unproven. Keep the threshold intact. If this recurs in hosted CI, compare the unpatched commit under matching load and capture each scan duration before changing application code.

**Independent output check.** I linked the deterministic probe (`dist/review/Probe.swift`) against patches 6 and 7 separately and compared each output with the pinned baseline. Both matched all 650 records byte for byte, including 400 change reports and 250 corrected phrases. To reproduce on these two isolated trees, use the earlier review's `compile.sh` with `-D BASELINE` on all three builds to select the original frame and choice interfaces. Run each executable with `--parity` and compare the outputs with `cmp`.

**Console log check.** Patch 1 had successful test totals but three individual completion lines were absent. I compared its test list with the combined suite after removing the other patches’ test changes. All three missing cases passed in a separate serial run on the original binary. The counts above exclude those extra executions.

## Reproduction

Each iteration used the 171 files exported by `git archive` from the pinned commit. SwiftPM used lockfile revisions, local cached dependencies and a private home. The clean seed contained only dependencies built with `swift build --target MCP -j 2`. Each run copied that seed to a fresh location, applied just one patch, verified every source file against the archive and checked the source hashes again afterward. No compiled Tandem object was reused across patches.

For an equivalent run without the dependency warm-up, start at the review worktree root with the locked dependencies available. Keep the optional live test variables and provider credentials unset. Run one directory at a time.

```bash
set -euo pipefail
base=1642400dbcbc652af6c834b0c05f92ca502d4196
for patch in "$PWD"/dist/review/patches/*.patch; do
  copy=$(mktemp -d)
  git archive "$base" | tar -xf - -C "$copy"
  (
    cd "$copy"
    git apply --no-index --whitespace=error "$patch"
    swift build --force-resolved-versions -j 2
    swift test --force-resolved-versions -j 2
    TANDEM_OUTPUT_DIR="$copy/preview" scripts/bundle-app.sh debug
    codesign --verify --deep --strict "$copy/preview/Tandem.app"
  )
done
```

The CI-equivalent stages were build, full test suite and ad-hoc debug bundle. The local wrapper pinned dependency revisions and limited compiler jobs to two. Both the script and the runner verified each signature. The commands emitted existing Command Line Tools linker search-path warnings. The local runs did not install an app, change permissions, capture a live screen or physical voice, run a release build or contact a paid provider.

## Before merging

Run the hosted macOS Swift workflow on the eventual PR heads. Review the patch-specific risks (`dist/review/PRs.md`) and run the appropriate opt-in Mac checks on disposable targets. Patches 2, 3 and 4 share MacExecutor. Patches 2 and 4 also share LocalCommandRouter, patches 3 and 6 share UIDiff, and patches 4 and 7 share IdaUXTests. Rebase and retest the integration after changes to these files. No pushes or PR changes were made.
