# Tandem test audit, 25 December 2026 UTC

The measurements below describe the original isolated experiment. Integration on top of #50 and #54 retains their modal cancellation synchronization, streaming assertions and inexpensive prefix check. It adds the split-token candidate scan, a timed split-SSN fixture and an explicit check of the modal stop result. The ten runs below predate this integration.

The baseline is `1642400dbcbc652af6c834b0c05f92ca502d4196`. The local draft combines one redundant assertion removal, a faster sibling scanner and a fix for a cancellation race in the MCP test. The project still has 382 test functions. The revised runs retain every original test scenario.

| Metric | Original main | Streaming trim only | Revised patch |
| --- | ---: | ---: | ---: |
| Full runs passing | 8/10 | 2/3 | 10/10 |
| Full runs blocked or incomplete | 0 | 0 | 0 |
| Timed redaction cases per run | 3 | 3 | 4 |
| Median redaction test | 0.659 s | 0.630 s | 0.105 s |
| Median Swift Testing execution | 50.238 s | 45.370 s | 44.941 s |
| Median command wall | 57.485 s | 50.754 s | 50.294 s |
| Hosted CI wall | 186 s | Unmeasured | Unmeasured |

The revised redaction test took at most 209 ms for all four cases combined across ten runs. Each case retains its own strict 500 ms wall limit. The host load changed between samples, and the hosted workflow has not run this patch. No CI speedup is claimed.

### What changed in the follow-up

**Siblings.** The previous scan built successively longer combinations of neighboring controls and ran two regular expressions at each step. This repeated work even when the entire group contained no plausible short token. The new check reuses the API key and SSN pattern bodies to reject such groups in a single pass. No outer boundary checks apply to the group. The detailed scanner still owns the decision and the exact UTF-16 spans. Other secret families retain their own checks. This adds a temporary concatenation per sibling group and an extra preliminary scan on groups with real candidates.

The test retains the original non-ASCII, ASCII and malformed JWT fixtures, 999 fields apiece. It still requires empty masks and checks elapsed wall time with ContinuousClock strictly below 500 ms for each. A fourth timed case includes 999 fields in multiple groups, with a split SSN abutting numeric fields. Exactly the two secret-bearing boxes must be masked. No trial is retried or discarded.

**MCP.** The old background semaphore wait could time out three seconds after the waiter started. When the main actor was delayed, it could skip cancellation entirely. I copied the modal routine and the test into a private Swift Testing package, delayed entry by 3.25 s and observed both original failures. Normal entry passed. Now a callback in modal mode releases a dispatch group, whose explicitly sendable callback requests cancellation from a background queue. Normal and delayed entry both passed. The test still requires abort and denial, and it additionally requires an explicitly stopped run loop within the unchanged two-second modal window. No real dialog was opened and production approval behavior was left untouched. The CI log cannot confirm that this exact schedule occurred.

### Independent checks

I compiled the original and revised redactors into a private Swift 6 debug harness. For 42 synthetic inputs at varying splits, with neighboring labels, Unicode, empty fields, malformed values and different parents, all 11,346 comparisons had identical mask counts, labels and UTF-16 ranges. Of those, 8,774 produced masks and 2,572 did not. The sample cannot establish equivalence for every possible input.

In temporary copies, adding outer SSN boundaries to the preliminary scan made only the split SSN case miss its masks. Removing the cancellation guard from the modal return made the late-approval check fail with both normal and delayed entry. These intentional failures were separate from the suite runs.

A separate same-process benchmark alternated which scanner ran first, using eight trials per fixture and version. All 64 scans produced the expected masks. CPU timing is diagnostic only. The test still measures elapsed wall time.

| Fixture | Baseline median wall | Revised median wall | Baseline median CPU | Revised median CPU |
| --- | ---: | ---: | ---: | ---: |
| non-ASCII | 265.33 ms | 14.91 ms | 122.09 ms | 12.66 ms |
| ASCII | 219.84 ms | 15.64 ms | 80.93 ms | 12.44 ms |
| malformed JWT | 59.97 ms | 51.46 ms | 37.34 ms | 32.92 ms |
| split SSN | 188.22 ms | 29.57 ms | 71.87 ms | 14.51 ms |

The 34 focused tests, including all ShutdownTests, ChatStreamTests and StreamingPlannerTests, passed. The ten complete reruns used the same prepared binaries with no parallel test execution. All 4,120 cases passed. The same 12 opt-ins were skipped each time. There were no retries, blocked runs or incomplete runs. The revised debug build, bundle, plist lint, deep strict signature check, diff check and reversible patch validation passed. The local artifacts include the per-run data and the alternating measurements. No changes were published.

## Local review files

The local `dist/test-audit/` directory contains the revised draft PR, `measurements.csv` for all 23 full runs, and `paired-redaction.csv` for the 64 paired benchmark samples. Apply `tandem-tests.patch` alone to the baseline. The older `tandem-streaming.patch` is already included. The inventory, focused streaming coverage, initial scan timings and PR history remain available separately.

## Scope and decisions

I screened 32 Swift files across the app, core and MCP test targets. I compared adjacent and repeated assertions, checked small tests and helper calls, reviewed opt-in and compatibility paths, and traced candidates to their production callers. This was a risk-based review. A text match or a short function did not establish redundancy.

| Decision | Test at the baseline | Evidence |
| --- | --- | --- |
| Trim | `StreamingPlannerTests.holdsBackSplitMarkerAndFlushesOnlySafeText`, lines 160–182 | The non-echo branch collects a local `[String]` on the main actor. Exact equality with `["safe ", "MARKET"]` implies that joining the same two strings with no separator produces `"safe MARKET"`. No intervening code mutates them. The join itself belongs to the Swift standard library. The exact event boundary catches an early prefix release even if the final text is correct. |
| Keep | The other branch of that same test | A completed marker must throw `invalidResponse` and only the safe prefix may already have been emitted. Its output check is independent. The safe completion must still dispatch `listApps`. |
| Keep | `PanelTests.pointerTakeover` and `CorrectionTests.onlyAMovedPointerIsATakeover` | A per-axis threshold instead of Euclidean distance misses (6, 6) but still detects (9, 9). The core test also distinguishes a missing pointer. |
| Keep | `ChangeCheckTests.approvalWithoutAnAppDoesNotBindALaterOne` | The two identical context calls bind state and model separate pre-review and pre-dispatch reads in AgentLoop. Commit `f4fd17e` closed an approval gap. |
| Keep | `StdioTests.signalsStopWithStdinStillOpen` | No inline expectation. Its helper verifies bounded exit, exit reason, status and clean stdout. The child and pipe are real. |
| Keep | `StdioTests.toolAnnotations`, `ToolCallTests.listMatchesTheStrictPlannerSchemas`, `CoreTests.testToolSchemasMatchDecoders` | The wire inventory, schema shape and decoder compatibility can break independently. Type checking cannot validate the JSON clients receive. |
| Keep | `SettingsFormTests.defaultProviderIsStillLocalQwen`, legacy preference tests, `DecisionRouterTests` | The local default, decoding older settings and runtime routing through an existential planner are separate contracts. A planner type check alongside behavioral assertions could be simplified later, but fallback-only type checks still detect routing mistakes. |
| Keep | `LoopTests.testExecutionRequestRetainsClarificationAndBlockerReplies` | The fixture supplies permission for early completion. This tests whether the loop honors it. It does not validate the real planner's classification of each phrase. A follow-up could exercise those phrases through ChatPlanner. |
| Keep | Timing, correction, streaming fallback, redaction, desktop and cancellation cases | Historic failures, independent privacy requirements and real deadline behavior warrant retention. A slow test, an optional test or a legacy input alone is insufficient evidence for deletion. |

No whole test qualified for deletion. I found no confirmed literal tautology, purely framework-only function, static type guarantee or obsolete contract that justified removing another case. The two tests revised for stability remain in the suite. The local inventory lists each function and its check locations on the baseline.

The streaming behavior came from PR #17 (`bb89491`). `ChatPlanner.send` holds back possible key prefixes as it consumes `ChatStream` deltas. `Agent.run` and `Agent.prepare` construct the planner. The app collects emitted fragments in `AppModel.record`. The CLI excludes them from its event log. The removed line calls no production code. The exact fragment comparison still checks content and event boundaries.

## PR continuous integration

From 25 November 2026 00:58:33 UTC through 25 December 2026 00:58:33 UTC, GitHub Actions returned 105 distinct `pull_request` runs, all completed on attempt one. The repository history in this window begins on 14 December. All PR workflows were Swift. Wall time uses creation through final update. The median was 114 s and the nearest-rank p90 was 199 s. Across the 100 successes the median and p90 were the same. The latest ten successes took 195.5 s at median, with 337–382 discovered functions as the suite grew.

| PR and failed workflow | Diagnosis from job logs |
| --- | --- |
| [#17](https://github.com/Sdefendre/tandem/actions/runs/50205931372) | Swift concurrency errors in CLI timing state, before tests. |
| [#21](https://github.com/Sdefendre/tandem/actions/runs/50560509705) | Swift concurrency errors in CLI highlight state, before tests. |
| [#41 first](https://github.com/Sdefendre/tandem/actions/runs/51210326135) and [second](https://github.com/Sdefendre/tandem/actions/runs/51210973145) | Same Swift concurrency error passing the CLI key, before tests. |
| [#42](https://github.com/Sdefendre/tandem/actions/runs/51439707687) | `ShutdownTests.cancellationWakesTheModalLoopAndDeniesALateApprove` did not observe abort and accepted the simulated late approval. The [next run](https://github.com/Sdefendre/tandem/actions/runs/51441897911) passed after [only spelling code and its tests changed](https://github.com/Sdefendre/tandem/compare/a735346ba3923f17017691eb881597078e60a288...10febc2eaec1366205bfee7d54680b162556656c). |

Overall failures were 5/105 (4.76%). Four compile failures were explained. One failure has an unresolved root cause, 1/105 (0.95%) overall or 1/101 (0.99%) among runs that reached tests. A later success on a different commit is insufficient to prove a flake. The local investigation above reproduced a plausible schedule and removed the separate pre-entry timer.

### Where CI spends time

The [exact baseline push](https://github.com/Sdefendre/tandem/actions/runs/51443346044) took 186 s. From log timestamps, the build step took about 104 s, the test step about 61 s including 37.70 s of reported build work and 15.395 s executing tests. The bundle step reported another 6.25 s of build work. For the ten newest successful PR runs, median steps were 106 s for build, 68 s for test and 9 s for bundle. The median test execution within those runs was 14.910 s. Step medians are separate statistics.

There is no hosted after-run. One local array join is too small to target this bottleneck. A separate experiment could build all products and tests together with `swift build --build-tests`, run `swift test --skip-build`, then package the same verified debug products without repeating the build. Keep the script's standalone build path, plist validation, signing, verification and protection for existing apps. Benchmark paired cold runs on the same macOS and Xcode image before changing CI.

## Local evidence and scope

The project-specific local history review used nine matching session records and the project commit history. Five records contained Swift test commands. Across the available outputs, seven current function names had earlier failure signals. These included the loop timeout, correction capture after failure, unrelated provider errors during streaming, long-value excerpts and three optional desktop checks. The signals do not establish seven independent product bugs. In particular, #26 addressed a false pass, #27 stopped late correction capture and #40 isolated a timeout test from main actor contention. All seven functions were preserved. Raw history and private logs are excluded. The search may miss sessions without a matching project reference, and truncated logs cannot establish the absence of prior failures.

### Local protocol

The machine ran macOS 27.4 on arm64, Apple Swift 6.4.4, debug mode and the Xcode toolchain selected only for these processes. The clean detached checkout used copies of cached dependencies pinned by Package.resolved, isolated home, defaults, temporary and cache directories and a minimal environment. There were no model credentials or external model calls. Provider tests used local loopback fixtures or URLProtocol stubs. All runs were sequential and used one Swift build job. The bundle script itself specifies two compiler jobs and ran separately. The shared host was busy and the workload changed during the experiment.

For the revised build, first apply the four-file patch to a disposable Mac checkout at the baseline. For the original measurements, leave the checkout unchanged. In both cases, use a separate temporary output folder, a clean environment and no Tandem opt-in flags. Run the first two commands once, then execute the last command ten times, saving each exit status and timing even on failure.

```sh
swift build -j 1 --force-resolved-versions
swift build -j 1 --force-resolved-versions --build-tests
swift test -j 1 --force-resolved-versions --no-parallel --skip-build
```

For isolation I also supplied private SwiftPM cache, configuration and security paths, plus the local toolchain's deprecated `--skip-update` switch. The original clean build took 600.842 s wall and the subsequent test preparation took 250.092 s. Neither is part of the warm timings. The runner emitted one summary per bundle (MCP 25, Core 308, App 49). Execution is the sum of those three reported durations. Command wall uses a monotonic clock around SwiftPM, including launch and runner overhead. I verified each executed and skipped function name against the source inventory.

Each full run discovered 382 functions in 32 suites, executed 370 functions (412 cases with parameterized inputs), and skipped the same 12 opt-ins. Five local desktop/provider cases, three overlay cases, the audio fixture, the synthetic vision probe, the voice launch and the render-evidence case stayed off. No installed-app, real desktop automation, microphone, external provider or permission changes were exercised. Passing Swift Testing summaries include skipped functions in their discovery count.

### Historical checks on the intermediate streaming trim

The warm build and all 26 selected tests passed using `swift test -j 1 --no-parallel --filter 'StreamingPlannerTests|ChatStreamTests'`. Then I repeated the same full warm command three times. Runs one and three passed. Run two exceeded the sibling scan threshold at 501.036 ms. All 13 pre-fix full runs completed, including the three with failed assertions. No run was blocked.

`TANDEM_OUTPUT_DIR` pointed to a fresh private directory for `scripts/bundle-app.sh debug`. The bundle build, ad hoc signing, separate `plutil -lint` and `codesign --verify --deep --strict` checks passed. The preview was neither installed nor launched. `git diff --check` passed. The patch applied to a clean baseline copy, matched the worktree file, and reversed to the original bytes. Its diff removes one test line. Production, test helpers, package resolution and CI files have zero changed lines.

### Timing failures before the stability fix

The ten baseline runs all finished. Runs 4 and 7 failed only `siblingScanningIsLinearAndFast` at `Tests/TandemCoreTests/RedactionTests.swift:467`. A single 999-field scan exceeded 500 ms in each run (532.803 and 531.056 ms). The expected empty masks passed. The original test did not identify the slow input. The other eight runs passed, as did the MCP modal test in all ten. Observed failed-run rate was 20% (2/10), or 2/3,700 function executions (0.054%). The failed assertion is known, while the exact reason for crossing the deadline is unresolved. The observations share a host and binaries. They are not an estimate of the CI failure rate.

I separately compiled the original SecretRedactor.swift and the three test fixtures in a private Swift 6 debug harness. Each of two batches of six sequential trials measured ContinuousClock wall time and process CPU time around each asynchronous scan. All 36 scans returned the correct empty mask. In batch one, median wall and CPU times in ms were 138.41 / 107.32 for non-ASCII, 111.33 / 78.16 for ASCII and 51.37 / 37.52 for malformed input. That batch peaked at 243.42 ms (128.51 ms CPU).

After the three streaming-only runs, I reran just the redaction and modal cancellation tests together three times. The modal test passed each time. Redaction timing failed twice, first at 744.504 ms, then at 1,130.856 and 1,049.409 ms on the third attempt. These failures reproduced without the edited streaming test running.

Immediately afterward, the same diagnostic binary exceeded 500 ms in seven of 18 scans, all six non-ASCII samples and one ASCII sample. Maximum process CPU time was 145.16 ms. The longest elapsed time was 1,337.66 ms with only 132.64 ms of process CPU. This strongly implicates time spent waiting for CPU or other resources in the reproduction. The full-suite failures themselves were not CPU-profiled.

The follow-up preserves both checks and labels each case. A single fixed-size timeout does not by itself prove linear scaling. No threshold was loosened.

## Earlier coverage comparison for the streaming-only edit

I ran just the affected test with instrumentation in a temporary SwiftPM package containing all 36 unchanged TandemCore source files and the original streaming, loop and redaction test files. I used Swift 6 mode, the same platform minimum and toolchain, and `swift test --build-system native --disable-xctest -j 1 --no-parallel --enable-code-coverage --filter holdsBackSplitMarkerAndFlushesOnlySafeText`. The native backend is deprecated and was confined to the focused probe. I repeated after copying in only the one-line diff and compared LLVM's production file records by name, source position and execution counts.

| Focused production metric | Before | After |
| --- | ---: | ---: |
| Core lines reached | 513 | 513 |
| Core regions reached | 255 | 255 |
| Core functions reached | 96 | 96 |
| ChatPlanner lines reached | 227 | 227 |
| ChatStream lines reached | 57 | 57 |

Every production coverage segment and hit count matched. The comparison is limited to this single test. This comparison predates the scanner change. It documents the streaming assertion removal only.

Private negative controls ran a copy of each version with three altered fixtures. Both versions rejected all three. Resplitting the safe string into a different event sequence with the same joined text failed only the retained array assertion. A different final character failed both checks before and the array check after. Making the expected-rejection case return a valid action still failed both its error and safe-prefix expectations. These six deliberate failures were outside the full-suite sample.
