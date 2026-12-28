# Separating actions from completion · 27 December 2026

On `d60bb75`, `PanelTests.createDisposableNote()` found zero files with the requested text. The local model proposed `create_note` with the right text and `done` in the same response. `ChatStream` correctly rejected that response before dispatch. The first-action instruction now explicitly forbids mixing `done` with another tool and asks the model to wait for results. Independent actions can still share a turn.

While this change was being tested, [PR #82](https://github.com/Sdefendre/tandem/pull/82) landed on `main` as `cc4f09c`. It changed how Tandem handles a trailing `done`. The prompt still helps the model avoid an early report, and the test still needs to verify cleanup. This change leaves the parser and execution rules from #82 intact.

## Reproduce

Use an unlocked Mac and the [local Qwen setup](../../README.md#run-locally). Use `d60bb75` to reproduce the original failure. The panel test requests a Finder reveal. It requires exactly one new file with the expected text and removes it. It also requires one successful action and a finished trail before the child can exit with status 42.

```sh
TANDEM_LOCAL_E2E=1 swift test -j 2 --no-parallel --filter createDisposableNote
swift test -j 2 --filter StreamingPlannerTests
```

The comparison used arm64 macOS 27.4, Swift 6.4.4, debug builds and the README's Qwen3 1.7B Q4_K_M model and server flags. Point the CLI at a loopback recorder with `--base-url` and capture the first streaming request with `--tools create_note --max-steps 3 --timeout 30` and the panel test's goal. Replay just that request against the local server with different six-character markers and compare the parsed arguments. No tools ran in the replay.

| First response | Original | Revised |
| --- | ---: | ---: |
| `create_note` and `done` together | 11/11 | 0/11 |
| Only `create_note`, with exact text | 0/11 | 11/11 |

Three markers were used to compare instructions, then eight more to check the selected wording. The note argument was exact in all 22 responses. These samples cover one model and configuration.

## Tool-call validation

This sanitized fixture represents the premature report. For streaming, send each call as an indexed delta in the same response, then finish with `tool_calls`.

```json
{
  "choices": [{
    "finish_reason": "tool_calls",
    "message": {
      "role": "assistant",
      "tool_calls": [
        {"type":"function","id":"a","function":{"name":"create_note","arguments":"{\"text\":\"Tandem local check 62F523\"}"}},
        {"type":"function","id":"b","function":{"name":"done","arguments":"{\"message\":\"Created.\"}"}}
      ]
    }
  }]
}
```

On `d60bb75`, with and without the prompt change, the CLI rejected both forms after one request. Neither dispatched an action or wrote a note.

On `cc4f09c`, the expected behavior is different. Tandem discards a trailing report, runs the valid action once, and requests a fresh report based on its result. A `done` before another call, including another `done`, still invalidates the response before dispatch. The streaming planner tests cover both policies in buffered and streaming modes.

## Test process shutdown

The first run with only the planner change returned status 0 without a failed file assertion. Five focused repeats passed. To investigate in a disposable checkout, I registered an `atexit` handler immediately after `verifyDisposableNote()` returned. It recorded entry, waited 600 ms, then recorded completion. This widened the interval in which AppKit could finish closing the window while another thread exited.

With the original exit closure, both runs entered the handler after verification and cleanup, then exited with status 0 before it finished. With `@MainActor` on the closure, both runs completed the handler and exited with status 42. Keeping verification and exit on the main actor prevents the competing window teardown during exit. The final test has no delay or handler and still rejects status 0.

## Verification on the original base

The debug build passed all 472 default tests. All 16 tests skipped by default passed with their opt-ins enabled in separate groups. The panel test passed with the local model and left no disposable note behind. The debug bundle passed property list and signature checks.

The desktop evaluation scored 10/10, including early planning at 306 ms against the 650 ms budget. One earlier overlay run observed the foreground app changing to Finder. The unchanged overlay test passed on rerun and in the final run.

Voice tests used generated speech and injected transcripts. The synthetic Qwen3-VL 2B probe passed its threshold with 27/32 correct, including only 3/8 digit samples at 448 pixels. These runs did not test physical microphone input, live screen recognition or hosted models.

## Verification after rebasing onto `cc4f09c`

All 478 default tests passed, including the success and failure cases for replacing a premature report in both response modes. The opt-in disposable note test passed with local Qwen and left no file behind. The first planner request matched the revised request used in the comparison above. Reversing the fixture to put `done` before `create_note` produced an invalid response error after one request in each mode, with no action dispatched.
