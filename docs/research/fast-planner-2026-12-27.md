# DeepSeek planner requests · December 27, 2026

Tandem sends one extra field on each of the two hosted routes tested. The loopback control used the same model ID as OpenRouter and stayed byte-identical. These are request measurements only. No DeepSeek or OpenRouter key was available for live trials, so time to first tool call, model accuracy and provider acceptance remain unmeasured.

## Method

On arm64 macOS 27.3 with Apple Swift 6.4.2, I ran the same [capture test](../evidence/zerodive-fast-planner/Capture.swift) on [main at 914c8f9c](https://github.com/Sdefendre/tandem/commit/914c8f9c4e6c890839d5c58e72975cb76c607abe) and [the planner at 8f3e34ce](https://github.com/Sdefendre/tandem/commit/8f3e34ce364e45e7e0fe630ed258dc2f7e039d69). The test calls `ChatPlanner.next()` with “Which apps are open?”, streaming on, empty history and only `list_apps` and `done` available. A session-specific `URLProtocol` captures the POST body before network I/O and returns a synthetic tool call. No API key, executor, installed app or live desktop data is involved.

| Base URL and model | Before (bytes) | After (bytes) | Exact insertion |
| --- | ---: | ---: | --- |
| `https://api.deepseek.com` · `deepseek-flash` | [1,851](../evidence/zerodive-fast-planner/before/direct.json) | [1,882](../evidence/zerodive-fast-planner/after/direct.json) | `,"thinking":{"type":"disabled"}` |
| `https://openrouter.ai/api/v1` · `deepseek/deepseek-v4.1-flash-1214` | [1,870](../evidence/zerodive-fast-planner/before/router.json) | [1,900](../evidence/zerodive-fast-planner/after/router.json) | `,"reasoning":{"enabled":false}` |
| `http://127.0.0.1:18642/v1` · same model ID | [1,870](../evidence/zerodive-fast-planner/before/loopback.json) | [1,870](../evidence/zerodive-fast-planner/after/loopback.json) | None |

Removing just the inserted bytes reproduces the corresponding baseline exactly, including all messages, tool schemas, tool choice and streaming flags. The [speculative plan test](../../Tests/TandemAppTests/CorrectionFlowTests.swift) separately checks a real loopback request against the submitted planner's payload and consumes the cached reply.

## Checks

At `8f3e34ce`, `swift build`, an isolated debug bundle with strict signature verification, all 11 bundle guards and all 10 local parity probes passed. The first plain `swift test` could not locate TestingMacros. Both the explicit plugin run and a subsequent plain run reported the same 471 tests across three targets, with 455 passed, 16 skipped and zero failures. All seven new tests ran.

The hosted request assertions failed on the baseline. The three fallback tests failed before the retry change. The passing versions cover buffered and streamed HTTP 400 responses, both orders of streaming and thinking rejection, per-run reset and ignored reasoning deltas.

## Reproduce

From a checkout containing the evidence, export the two revisions into a fresh temporary directory and run the test once per revision. The explicit plugin flag is the [standalone Command Line Tools workaround](../../README.md#run-locally).

```sh
set -eu
evidence="$PWD/docs/evidence/zerodive-fast-planner"
mkdir -p .build
scratch="$(mktemp -d "$PWD/.build/capture.XXXXXXXX")"
for side in before after; do
    case "$side" in
        before) revision=914c8f9c4e6c890839d5c58e72975cb76c607abe ;;
        after) revision=8f3e34ce364e45e7e0fe630ed258dc2f7e039d69 ;;
    esac
    mkdir "$scratch/$side"
    git archive "$revision" Package.swift Package.resolved Sources Tests | tar -x -C "$scratch/$side"
    cp "$evidence/Capture.swift" "$scratch/$side/Tests/TandemCoreTests/"
    (
        cd "$scratch/$side"
        CAPTURE_DIR="$PWD/captured" swift test --disable-xctest -j 2 \
          -Xswiftc -load-plugin-library -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib" \
          --filter captureFastPlannerBodies
    )
    for name in direct router loopback; do
        cmp "$scratch/$side/captured/$name.json" "$evidence/$side/$name.json"
    done
done
```
