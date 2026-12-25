# Tandem audit verification, December 24, 2026

Tested the local changes based on `1642400dbcbc652af6c834b0c05f92ca502d4196` on Apple silicon with macOS 27.4 and Swift 6.4.4. The test processes ran without Gemini routing. Both model servers ran offline on loopback, one at a time.

## Regressions

Before the planner and queue fixes, three new tests reproduced premature completion, a missing execution requirement for scrolling, and a discarded correction taking the place of a later identical phrase. The same tests passed after the changes. The planner test feeds chat completions through the real planner and agent loop with a recording executor.

The revision test cancels both immediately and after a loopback provider receives a request. A separate highlight test delivers the first window’s dismissal after the second window appears. The two redaction helper tests also passed from a relocated test bundle. A counting wrapper beside that bundle recorded all nine invocations of the adjacent helper.

## Reproduction

Run from the repository root with an unlocked desktop. The desktop checks can bring Calculator and Finder forward. The note check verifies a uniquely marked temporary file and removes it.

```sh
swift build -j 2
swift test -j 2 --no-parallel
TANDEM_OUTPUT_DIR="$(mktemp -d)" scripts/bundle-app.sh debug
```

Use the [local end-to-end checks](../../README.md#local-end-to-end-checks) for the optional groups. Set `TANDEM_RENDER_EVIDENCE` to an empty temporary directory for the panel export and `TANDEM_AUDIO_FIXTURE` to an existing speech fixture for the endpoint test. Run the model tests separately with the [local Qwen setup](../../README.md#local-model) and the [live vision server](../live-vision.md#start-a-local-model).

## Results

- The final suite covered 389 test functions, including all 12 opt-in tests. Parameterized functions count once. The main verification run included the desktop, audio and rendering options. A second group used the four local integration tests and a third ran the vision probe.
- On two loaded runs, a check of sibling redaction exceeded its 500 ms limit per input group. The scanner now skips split API key and SSN searches when the entire group contains no hyphen, underscore or uppercase A. Future format rules must preserve or update that check. New coverage checks each marker across field boundaries. The focused timing test completed all three groups in 50 ms. The full-suite run took 28 ms for the same test with the original limit.
- The debug app and helper passed strict code-signature verification. Both Mach-O UUIDs matched the corresponding build products.
- Qwen3 1.7B passed the Finder follow-up and disposable note checks. The approval, interruption, queued correction and overlay checks passed.
- An injected final transcript brought Calculator forward once. An existing audio fixture produced one endpoint about 414 ms after its last audible block.
- Qwen3-VL 2B Q8 recognized all 16 target locations or absences. It read 8 of 8 digit strings at 224 pixels and 3 of 8 at 448 pixels. The probe uses synthetic images.

The preview was signed ad hoc and launched for its permission report. This check did not replace the installed app, grant permissions, record microphone input, send live window images, or exercise physical approval clicks. The speech benchmark harness was compiled separately. The local build used the debug configuration. The standalone speech harness still reports the macOS 27 deprecation of the audio tap callback API.
