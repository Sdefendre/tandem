# Mac mini verification, December 14, 2026

The tests ran on an M4 Mac mini with macOS 27.3 and Apple Swift 6.4.2. Times in the trails are UTC. The date here is local to New York. The CLI ran in the T3 Code shell using the same TandemCore loop as the app.

## What ran

The local model was Qwen3-1.7B-Q4_K_M served by llama.cpp on loopback. The [setup commands](../../../README.md#local-model) reproduce the final server configuration. Early attempts used the same verified GGUF with the server's default sampling and output limit. The model was run under the alias `Qwen3-1.7B-Q4_K_M`. No credential was required. Probes with the available OpenAI key returned HTTP 429 for gpt-4.1-mini and gpt-4o-mini, and HTTP 404 for gpt-5-mini. No local server responded on 11434 or 1234.

Each CLI run restricted tools to the relevant action and `done`. A finished event means the planner returned a report. A failed action is still a failure. The JSONL omits free-form arguments, raw UI observations, credentials, model reports and screenshots. It can include a standard folder name and an allowlisted application ID. The following are selected real runs, including failures.

| Task | Observation | Action trail |
| --- | --- | --- |
| Create a temporary note | Wrote exactly `Tandem demo 12 x 34 = 408`. A separate Swift check read the bytes, checked the digest and removed the fixture. Finder reveal was requested and could not be seen. | [Completed run](note-finished.jsonl), [earlier invalid model reply](note-first.jsonl) |
| Check running apps | The model reported TextEdit and Safari running. An independent check found both processes. The app also completed this read-only task. | [CLI](running-final.jsonl), [app trail](trail.png) |
| Calculate 12 × 34 | The first proposed script tried to control Terminal and was declined. For a separate run the operator inspected and approved only the literal expression `return 12 * 34`. The model reported 408. The helper independently returned [408](helper-result.txt). This used AppleScript arithmetic without the Calculator UI. | [Rejected](math.jsonl), [approved](arithmetic.jsonl) |
| Open TextEdit | Launched. Foreground verification failed. No typing or document creation was attempted on the locked screen. | [CLI](textedit.jsonl) |
| Show Downloads | Finder accepted the folder request. Focus failed and the folder view could not be verified. | [CLI](finder.jsonl) |
| Visit a web page | The operator reviewed and approved opening only `https://example.org/` in Safari. Safari launched. Page load, focus and link clicking remain unverified. | [CLI](safari.jsonl) |

The coding agent answered three prompts through a terminal session. It declined one proposed script and approved two actions individually, the arithmetic expression and the Safari visit. The terminal check demonstrates interactive input. It cannot establish that the operator was human.

These runs preceded the final review changes to focus handling, fresh terminal input, UI-tree consent, typing consent and interrupted-result reporting. Several attempts stopped on malformed or parallel calls. For the final note and process checks we explicitly asked the model to call one tool alone, then answer in plain English. The parser only accepts final text after an observation. The screenshots below came from a real app session. A [separate CLI check](default-model.jsonl) used the built-in endpoint and model defaults after cleanup.

## Permissions and captures

[CLI](cli-permissions.json) and [Launch Services app](app-permissions.json) reported both Accessibility and Screen Recording false. Microphone was authorized (3) in the CLI and undetermined (0) for the app. Speech and Calendar were undetermined (0) for both. A [separate non-prompting Apple Events probe](apple-events.txt) from Swift returned -1744 for Calendar and Finder (consent needed), and -600 for Mail, Safari and TextEdit (not running at the time of the probe). No mail was read, drafted or sent. No calendar event was created.

The Mac was locked. The login window stayed frontmost in the [independent process and cleanup checks](verification.jsonl). Screen capture returned [could not create image from display](app-capture.txt). Per-run capture errors are beside the JSONL files. No desktop screenshot, real AX press, callout, pointer movement, hotkey or live speech result is claimed.

A temporary debug harness opened the real panel and onboarding window, supplied the read-only task to the app’s normal submit method, and exported the visible content views with AppKit `cacheDisplay`. It did not inject observations, draw a mock desktop or grant permissions. The instrumented build used the same UI as the accompanying source. The harness was removed after export.

[Idle panel](panel.png) · [Thinking](during.png) · [Completed trail](trail.png) · [Permissions](permissions.png)

The [normal quit requests](cleanup.txt) targeted only the TextEdit and Safari processes launched during the demo and the local Tandem build. Follow-up checks found neither demo app running and no matching temporary note. A Finder window or restored Safari tab could remain on the next unlock or launch. The locked session prevented checking that visually.
