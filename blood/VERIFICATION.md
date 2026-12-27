# Local verification

Second pass on Apple Silicon, December 27, 2026. The implementation tested was `9e26a2ae25e5efd83724c60c169dc4043777f49d`. The following documentation commit updates this report and the [mapping](README.md#source-mapping). The starting branch head was `ff0e8f1a92a553b83b6313f067faf3378c51addd`. Every milestone was pushed to `rewrite/blood`. No Swift, CI, distribution, or release files changed.

The Swift baseline and metadata comparisons use this branch’s unchanged Swift code at `914c8f9c4e6c890839d5c58e72975cb76c607abe`. The planner behavior was read separately with `git show 0f8a9092` and implemented in Blood. Main subsequently advanced to `23eea48`. Neither main commit is in this branch’s history.

| Check | Result |
|---|---|
| `blood check --all-errors` | Passed |
| `blood lint` | Exit 0, zero findings, including zero warnings |
| `blood build` and `blood build --release` | Both passed |
| `blood test` | 165 passed, 141 executed and 24 cached |
| `blood test --engine native --release` | 165 executed and passed, zero failures, skips or refusals |
| Swift Testing | 448 passed, 16 skipped, zero failures out of 464 |
| Real CLI and MCP comparison | All 19 ordered signatures and 17 default, 18 vision, 2 restricted tool schemas and annotations matched |

## SDK

The first pass installed the SDK. The [v0.0.24 release](https://github.com/anomalyco/blood/releases/tag/v0.0.24) macOS arm64 tarball and `SHA256SUMS.txt` were downloaded from GitHub. The tarball verified with `shasum -a 256 -c -` against the matching line. The archive was extracted under `.build/blood-sdk` in this worktree. No global SDK installation is needed. Project outputs and the SDK are local. Blood manages its default metadata cache.

```text
092cfc0b1a1b47b59e237d0ccf419a0c39ccc57e2f88b348fea947490574fac7  blood-0.0.24-macos-arm64.tar.gz
blood-0.0.24-macos-arm64.tar.gz: OK
```

## Swift baseline

From the repository root, Apple Swift 6.4.2, exit 0.

```sh
export TMPDIR="$PWD/.build/tmp"
swift test --disable-xctest -j 2 -Xswiftc -load-plugin-library -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

Swift Testing includes skipped tests in each run total. The three targets reported 26 MCP, 349 core and 89 app tests. Individual events showed 448 passed and 16 skipped, with zero failures. The second run counted pass, skip and failure events per the summaries below. The skip names shown are from the first pass on the same unchanged Swift baseline.

```text
➜ Test markerAppearsAtTargetAndDismissesWithoutTakingFocus() skipped.
➜ Test clearRemovesTheActualMCPWindows() skipped.
✔ Test run with 26 tests in 5 suites passed after 3.344 seconds.
➜ Test syntheticRecognition() skipped.
➜ Test spokenRequestHasExactlyOneEndpointAfterSpeech() skipped.
✔ Test run with 349 tests in 24 suites passed after 1.201 seconds.
➜ Test staleFadeCannotDismissTheReplacementHighlight() skipped.
➜ Test desktopTasks() skipped.
➜ Test renderPermissionsAndContinue() skipped.
➜ Test localShortcutReachesReviewWithoutProviderSetup() skipped.
➜ Test localPanel() skipped.
➜ Test createDisposableNote() skipped.
➜ Test catalogChoiceAndRoutine() skipped.
➜ Test renderLauncher() skipped.
➜ Test finalTranscriptLaunchesCalculatorExactlyOnce() skipped.
➜ Test teachingPanelsPersistUntilClearOrRunEnd(stop:) skipped.
➜ Test decliningReviewStopsCorrectionCapture() skipped.
➜ Test renderPanelWithCorrections() skipped.
✔ Test run with 89 tests in 10 suites passed after 20.285 seconds.
```

## Blood and integration checks

From the repository root, exit 0. The SDK was already present in the worktree. No credentials or live desktop grants were supplied.

```sh
export MACOSX_DEPLOYMENT_TARGET=15.0 PATH="$PWD/.build/blood-sdk:$PATH" TMPDIR="$PWD/.build/tmp"
cd blood
./verify.sh
```

[verify.sh](verify.sh) checks the package lock, runs the commands above and invokes [build-app.sh](build-app.sh). The bundle starts in hidden smoke mode. The script also compiles the native test programs, runs the Python subprocess tests and uses the actual Swift debug CLI for schema comparisons. The lines below are the successful final run. Integration checks are separate from the 165 Blood tests.

```text
blood 0.0.24 (store vintage #e480e909)
pkg: 0 verified dependencies
ok: check
ok: 0 lint findings
ok listed=0 picked=165 executed=141 passed=165 failed=0 skipped=0 refused=0 cached=24
ok: built tandem.main -> tandem
ok: built tandem.main -> tandem
ok listed=0 picked=165 executed=165 passed=165 failed=0 skipped=0 refused=0
Info.plist: OK
ok: built tandem.main -> ../.build/tandem-blood
ok: built tandem.script.main -> ../.build/TandemScriptBlood
ok: built tandem.app.main -> ../.build/Tandem Blood.app/Contents/MacOS/TandemBlood
PASS bundled app hidden startup
PASS CLI signatures, usage and three MCP stdio sessions
PASS stream 2 requests
PASS fallback 3 requests
PASS parallel 1 requests
PASS redirect 1 requests
PASS http 1 requests
PASS consent 1 requests
PASS SIGINT during wait
PASS SIGTERM during wait
PASS EOF during wait
PASS active and queued MCP cancellation, typed IDs, ping and reuse
PASS 32 synthetic digit and color fixtures
PASS speculative transport single use, mismatch and cancellation
PASS synthetic SCStream complete, stale, duplicate, blank and idle frames
PASS native JPEG blackout on synthetic 2x image
PASS AppleScript helper arithmetic
PASS permission status fields
PASS hidden AppKit correction order, Stop and revise, no replay, follow-up draft
PASS all 19 Swift CLI signatures and order
PASS 17 Swift MCP tool names, input schemas and annotations
PASS 18 Swift MCP tool names, input schemas and annotations
PASS 2 Swift MCP tool names, input schemas and annotations
```

An interim native test invocation refused to start when scratch space was scarce. A separate VM-only diagnostic ran 122 tests and refused 30 that require host effects. Neither is counted as a passing suite. The subsequent default and native release runs above completed with zero refusals.

### What the checks establish

- [reference.py](tests/reference.py) compares CLI signatures and order, MCP tool names, `inputSchema` and `annotations`. It does not compare prose or prove desktop execution. [signals.py](tests/signals.py) interrupts a five-second wait, tests a mismatched ID type, cancels a queued call and verifies a later ping and reuse of the original ID.
- [planner_tests.blood](tests/planner_tests.blood) tests the direct and routed DeepSeek payloads, unmodified providers, whole-word 400 detection, independent stream rejection and correction persistence. [loopback.py](tests/loopback.py) tests real CLI HTTP and SSE handling. No external model was contacted.
- [prefetch.py](tests/prefetch.py) and [probes.m](tests/probes.m) test one-use speculative response consumption, mismatches and cancellation with an inert loopback server. [app_tests.blood](tests/app_tests.blood) checks planner request matching, nearby session validity, permission states and Voice Arrows. [parity_tests.blood](tests/parity_tests.blood) uses simulated services for selected desktop scenarios.
- [blackout.m](tests/blackout.m) feeds generated Core Media pixel buffers into the stream handler and checks a two-scale JPEG mask. [benchmark_tests.blood](tests/benchmark_tests.blood) checks request shape, numerical output, missing token counts, bounds and medians. The 32 generated cards verify fixture creation only.
- [panel.m](tests/panel.m) checks hidden panel correction ordering, Stop and revise and draft recovery. Permission checks examine field names only. The helper evaluated only `return 6 * 7`.

### Live-Mac checks remaining

The following opt-in programs were built and left unrun. The marker briefly displays a ring on an unlocked desktop. The recognition probe sends generated digit and color cards to `local-vlm` on loopback port 18652. Neither is part of the offline pass.

```sh
../.build/blood-probes --marker
../.build/blood-probes --visual-probe
```

Actual AX notifications and target changes, physical approval, typed or spoken disambiguation, microphone input, speech output, global shortcuts, clipboard polling and insertion, the routine picker and real launches still require interactive verification. Keychain lookup and storage, permission requests, live ScreenCaptureKit streams, actual masked window quality and local vision latency were not exercised. The Swift desktop evaluation, live overlay and external model tests remain outside this run. Cooperative cancellation cannot force a blocked OS call to return.
