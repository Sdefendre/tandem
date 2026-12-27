# Local verification

Run on the Apple Silicon development Mac with the Swift reference at `914c8f9c4e6c890839d5c58e72975cb76c607abe` and the Blood implementation at `71550751b986c80a913b56ea4a4d1277da05cc74`. The documentation commit adds this report and the mapping. There were no Swift, workflow, release or signing changes.

## SDK

The [v0.0.24 release](https://github.com/anomalyco/blood/releases/tag/v0.0.24) macOS arm64 tarball and `SHA256SUMS.txt` were downloaded from GitHub. The tarball verified with `shasum -a 256 -c -` against the matching line. The archive was extracted under `.build/blood-sdk` in this worktree. No global SDK installation is needed. Project outputs and the SDK are local. Blood manages its default metadata cache.

```text
092cfc0b1a1b47b59e237d0ccf419a0c39ccc57e2f88b348fea947490574fac7  blood-0.0.24-macos-arm64.tar.gz
blood-0.0.24-macos-arm64.tar.gz: OK
```

## Swift baseline

From the repository root, Apple Swift 6.4.2, exit 0.

```sh
export TMPDIR="$PWD/.build/tmp"
swift test --disable-xctest -j 2 -Xswiftc -load-plugin-library -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib" >.build/blood-logs/swift.log 2>&1
```

Swift Testing includes skipped tests in each run total. The three targets reported 26 MCP, 349 core and 89 app tests. Individual events showed 448 passed and 16 skipped, with zero failures. Selected run summaries and every skip follow.

```text
➜ Test markerAppearsAtTargetAndDismissesWithoutTakingFocus() skipped.
➜ Test clearRemovesTheActualMCPWindows() skipped.
✔ Test run with 26 tests in 5 suites passed after 3.397 seconds.
➜ Test syntheticRecognition() skipped.
➜ Test spokenRequestHasExactlyOneEndpointAfterSpeech() skipped.
✔ Test run with 349 tests in 24 suites passed after 1.144 seconds.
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
✔ Test run with 89 tests in 10 suites passed after 19.101 seconds.
```

## Blood and integration checks

From the repository root, exit 0. The logs directory is local to the worktree.

```sh
export MACOSX_DEPLOYMENT_TARGET=15.0 PATH="$PWD/.build/blood-sdk:$PATH" TMPDIR="$PWD/.build/tmp"
cd blood
set -o pipefail
./verify.sh 2>&1 | tee ../.build/blood-logs/verified.log
```

[verify.sh](verify.sh) runs `blood --version`, `blood pkg lock`, `blood check --all-errors`, `blood test`, `blood build`, `blood build --release`, `blood test --engine native --release` and [build-app.sh](build-app.sh). The latter builds the CLI, script helper and application, then runs `TandemBlood --smoke` inside the bundle. The shell scripts contain the exact output paths, native compilation commands and integration checks.

Below is the captured output. The first test line includes cached successes. The native release line records execution of all 135 tests. Additional process and native checks are outside those counts.

```text
blood 0.0.24 (store vintage #e480e909)
pkg: 0 verified dependencies
ok: check
ok listed=0 picked=135 executed=26 passed=135 failed=0 skipped=0 refused=0 cached=109
ok: built tandem.main -> tandem
ok: built tandem.main -> tandem
ok listed=0 picked=135 executed=135 passed=135 failed=0 skipped=0 refused=0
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
PASS native JPEG blackout on synthetic 2x image
PASS AppleScript helper arithmetic
PASS permission status fields
PASS hidden AppKit correction order, Stop and revise, no replay, follow-up draft
PASS all 19 Swift CLI signatures and order
PASS 17 Swift MCP tool names, input schemas and annotations
PASS 18 Swift MCP tool names, input schemas and annotations
PASS 2 Swift MCP tool names, input schemas and annotations
```

[reference.py](tests/reference.py) invokes the actual Swift and Blood executables. It compares the ordered CLI signatures and MCP tool sets, `inputSchema` and `annotations` in default, vision and restricted sessions. It does not compare descriptive prose or prove equivalent actions. [loopback.py](tests/loopback.py) uses a local HTTP fixture and the real CLI. The in-memory Blood harness supplies planner, clock, approval and desktop responses to test policy. No external model was contacted.

[panel.m](tests/panel.m) exercises the real hidden panel, queues corrections and checks draft recovery after Stop. [blackout.m](tests/blackout.m) checks a generated two-scale bitmap through the native mask and JPEG path. The permission check validates field names without logging values. The helper evaluated only `return 6 * 7`.

## Additional diagnostics and limits

`blood lint` exited 1 with five `unwired_export` warnings and five advisory findings. The warnings identify tested logic without production callers. The frame selector has no live window producer, the panel has no discard-by-ID action, and Voice Arrows has no live input mode.

```text
src/corrections.blood:17:1: warning lint[unwired_export] (tandem.core.Corrections.discard): `tandem.core.Corrections.discard` is public and tested, but no production code reaches it: built and never wired in
src/frames.blood:13:1: warning lint[unwired_export] (tandem.core.Frames.refresh): `tandem.core.Frames.refresh` is public and tested, but no production code reaches it: built and never wired in
src/frames.blood:18:1: warning lint[unwired_export] (tandem.core.Frames.select): `tandem.core.Frames.select` is public and tested, but no production code reaches it: built and never wired in
src/speech.blood:3:1: warning lint[unwired_export] (tandem.core.arrows): `tandem.core.arrows` is public and tested, but no production code reaches it: built and never wired in
src/frames.blood:7:1: warning lint[unwired_export] (tandem.core.dimensions): `tandem.core.dimensions` is public and tested, but no production code reaches it: built and never wired in
```

No tests here grant permissions, drive a real target app, exercise a physical approval click, register a global shortcut, record microphone audio, speak replies, update Keychain items or capture a real window. Native implementations for those operations compile. Their interactive behavior remains unverified. The hidden smoke test checks window construction only. The Swift opt-in desktop evaluations, speech fixtures and visual evidence harnesses were not enabled.
