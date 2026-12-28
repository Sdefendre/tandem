# Reading digits in a live window · 27 December 2026

On `952336f`, the local model read the same disposable window as `287` at 224 px and `278` at 448 px. After the fix it read `287` at both sizes. The [previous probe](vision-probe-2026-12-27.md) smoothed only its synthetic inputs, so it could pass while the live encoder still delivered hard glyph edges.

## Reproduction

The test Mac ran macOS 27.4 on Apple silicon with Swift 6.4.4. Screen Recording and Accessibility were already available. A temporary AppKit process drew one centered string in black on an opaque white, borderless 224 pt square without a shadow. At 2× backing scale this yields a 448 px square. Use `NSFont.monospacedDigitSystemFont(ofSize: side / 3, weight: .bold)` with no smoothing in the fixture.

For the foreground check, a local harness inspected the fixture with `MacExecutor` and called `VisionBenchmark.capture` at each maximum edge. Its test approval callback accepted only the fixture PID, loopback destination and expected dimensions. A focus change stopped capture with `windowChanged`. The harness graded each approved JPEG with the digit prompt from `VisualProbeTests` because the stock benchmark asks about a button and discards the answer.

For repeatable batches without taking focus, the harness matched only the helper PID and window ID. It used the live ScreenCaptureKit configuration and `SCScreenshotManager` with `LiveObservation.freshFrame`, including Accessibility reads on both sides of capture. This exercised live pixels and masking. Only the foreground check exercised stream selection, focus validation and the review callback.

Use the Qwen3-VL-2B-Instruct Q8_0 model and matching projector from `scripts/local-vision.sh` on loopback. Submit one JPEG per request through `ChatTransport` at quality 0.75, temperature zero and a 12-token limit. Require an exact match after trimming surrounding whitespace. The strings were `613 287 904 356 520 839 472 195`.

## What changed

At 448 px the five wrong replies were `287 → 278`, `904 → 9 9 4`, `356 → 3 2 6`, `839 → 880` and `195 → 105`. A Core Image pass with zero blur on the same captures repeated all five errors. A Gaussian with a standard deviation of 0.5 px fixed all five. Prompt counts stayed at 70 tokens for 224 px and 217 for 448 px. Downscaling a 448 pt window from 896 to 448 px also avoided the errors without the filter. This points to sensitivity to sharp native glyph edges in this model and input path.

Live encoding now blacks out both sets of masks before smoothing, crops to the original extent and restores solid black masks before JPEG compression. This keeps hidden pixels out of the filter's visible neighborhood. A default test varies all the pixels under a mask and checks for identical JPEGs, a black mask edge and a softened visible edge at the original dimensions. The opt-in probe now passes unfiltered synthetic images through the live encoder. It failed at 3/8 on the original encoder.

## Fresh window results

| Scene | 224 px before | 224 px after | 448 px before | 448 px after |
| --- | ---: | ---: | ---: | ---: |
| Bold digits | 8/8 | 8/8 | 3/8 | 8/8 |
| Additional bold strings | 15/16 | 16/16 | 6/16 | 16/16 |
| Regular digits at one twelfth of the window width | 8/8 | 8/8 | 8/8 | 8/8 |
| Bold digits in a 448 pt window | 8/8 | 8/8 | 8/8 | 8/8 |
| Green circle left, center, right or absent | 4/4 | 4/4 | 4/4 | 4/4 |

The additional strings were `018 244 701 390 858 622 967 133 047 805 231 564 009 717 463 982`. At the default 768 px limit, a 384 pt window with the original bold strings improved from 7/8 to 8/8. The original encoder read `356` as `3 6 6`. A separate paired check on the same window with 14 pt regular digits scored 8/8 with and without smoothing at both 448 and 768 px.

Median encoding time over eight unmasked 448 px captures increased from 0.47 to 2.14 ms. The foreground harness took 29.69 ms to encode its first patched 448 px frame, including initial renderer setup. These timings exclude capture, approval and inference.

## Verification and limits

To repeat the synthetic regression, start `scripts/local-vision.sh` with the model files in place and run `TANDEM_VISUAL_PROBE=1 swift test -j 2 --filter syntheticRecognition` in another terminal. The patched probe scored 8/8 on digits and 8/8 on color targets at each size.

The isolated debug build passed 479 default tests plus property list and signature checks on a temporary app bundle. The same source and test changes in the main checkout passed all 16 opt-ins, including 10/10 desktop evaluation tasks. Voice checks used synthesized audio and injected transcripts. The foreground check used a test approval callback and a direct recognition prompt. It did not exercise manual approval in the installed app, microphone input or autonomous tool calls. Other windows, fonts and models may give different results.
