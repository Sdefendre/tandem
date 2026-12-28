# Early planning without a task window · 27 December 2026

The first [early-start probe](../../evals/parity/README.md) on `7311d24` took **939.770 ms** against the 650 ms budget. It still made one request during dictation and reused the reply when the final transcript added punctuation. The Swift test completed successfully, but the scorer awarded 9/10.

## Why a text reply opened a window

[The focus fix](focus-handoff-2026-12-27.md) skipped reactivating an app that already had focus. Before that check, writing `panel.allowsKey` still called the lazy `panel` getter, constructing an AppKit window and its SwiftUI content. Passing `panel` into `Agent.run` would also force creation even if the focus check avoided it. The probe never displayed the window.

In nine separate diagnostic runs, timestamps showed the first request arriving 272–290 ms after the start. Every run built the hidden window on the main actor for 55–98 ms, then skipped the activation wait. The initial outlier had no trace, so the full 940 ms cannot be attributed to the window. The isolated regression check reproduced the unnecessary allocation independently of machine speed.

The handoff now inspects only an existing panel. The executor consults the model at keyboard dispatch so it can still lock and release a panel first shown for approval. The 250 ms speech debounce, focus transfer when needed, 600 ms request window and 650 ms total budget are unchanged.

## Measurements

Arm64 macOS 27.4, Apple Swift 6.4.4, debug builds. Each entry is a separate test process. The first two series ran at different machine loads. The paired series alternated the two builds on the same Mac, starting each pair with the baseline.

| Series | Early-start time in run order (ms) | Full scores in run order (out of 10) |
| --- | --- | --- |
| Initial `7311d24` | 939.770, 570.895, 529.589, 494.746, 411.841 | 9, 10, 10, 10, 10 |
| Initial fix | 275.714, 295.628, 279.657, 278.409, 279.757 | 10, 10, 10, 10, 10 |
| Paired `7311d24` | 373.931, 357.068, 361.310, 372.493, 368.329 | 10, 10, 10, 10, 10 |
| Paired fix | 292.220, 273.306, 277.351, 276.984, 308.786 | 10, 10, 10, 10, 10 |

The median within-pair saving was **83.762 ms**. The ten fixed runs in the table each reused one planner request. After copying the patch to the original checkout, the final confirmation scored 10/10 at 278.876 ms. These samples include fixture setup and do not establish a worst-case bound.

## Repeat

Run `python3 evals/parity/run.py` in each checkout with another app frontmost. Check both `total_passed` and the `early-start` row. The measurements above used prebuilt tests, the same Swift probe and the runner's `summarize` function with unchanged `tasks.json`. Run `swift test -j 2 --filter CorrectionFlowTests` for the window lifecycle and keyboard checks.

The probe uses injected transcripts and scripted loopback replies. It measures submission without an existing task window. It leaves physical speech recognition, real key delivery and the latency of handing off a key panel unmeasured.
