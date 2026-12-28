# Focus handoff during early planning · 27 December 2026

On arm64 macOS 27.4 with Swift 6.4.4, the [early-start probe](../../evals/parity/README.md) reused one planner response on every run. Two of three runs on `52c071b` exceeded the 650 ms budget. The Swift test records observations even when the scorer awards zero points.

| Source | Early-start times in run order (ms) | Scores out of 10 |
| --- | --- | --- |
| `52c071b` | 745.175, 588.426, 710.040 | 9, 10, 9 |
| Same source with the focus check in `AppModel.handFocusToTarget()` | 417.524, 392.494, 380.838 | 10, 10, 10 |

A separate diagnostic run found Tandem inactive, its panel without keyboard focus and the captured app already frontmost. The first handoff took 449 ms including 195 ms of setup and an unconditional 250 ms wait. That wait came after the 250 ms partial-transcript debounce. The change skips reactivation and the wait only when the live target is already frontmost and neither Tandem nor its panel holds focus. A key panel still releases the keyboard and waits for the handoff.

To repeat, run `python3 evals/parity/run.py` three times on each revision with another app frontmost. Check `total_passed` and the `early-start` row in each result. These measurements used prebuilt debug tests, the same Swift probe and the runner's `summarize` function with unchanged budgets. Compilation and the separate instrumented run are excluded from the table.

This measures injected speech and a scripted loopback response. It includes fixture setup, so machine load can affect timings. It leaves microphone recognition, real key delivery and latency when the panel has keyboard focus unmeasured.
