# Skydive parity round log

## Baseline · 26 December 2026

**4/10** on [main at fa928c4](https://github.com/Sdefendre/tandem/commit/fa928c4bd6e0b2a6f5c0301939f234fc715a35c1). Median 10.5195 ms, nearest-rank p95 613.986 ms. The evaluator was added in the test target while production sources and the package manifest still matched that commit. A pilot also scored 4/10 before strengthening the pointer and request checks. The table records the first run with the final probes.

Run `python3 evals/parity/run.py` on arm64 macOS 27.3 with Swift 6.4.2. The [protocol](README.md) covers injected transcripts, a loopback chat script and simulated desktop inputs. These single-run timings include failed attempts and exclude compilation. The [machine-readable report](results.json) includes the Git tree ID of the measured Sources directory.

| Task | Baseline | ms | Round 1 | ms |
| --- | --- | ---: | --- | ---: |
| 1. early-start | Fail | 613.986 | Fail | 609.036 |
| 2. correction | Fail | 365.307 | Pass | 365.613 |
| 3. mode-switch | Fail | 318.382 | Fail | 313.670 |
| 4. takeover | Pass | 18.422 | Pass | 18.216 |
| 5. targeted-scroll | Fail | 0.178 | Pass | 182.765 |
| 6. annotations | Fail | 0.101 | Fail | 0.477 |
| 7. changed-frames | Pass | 0.923 | Pass | 2.880 |
| 8. ax-navigation | Pass | 0.582 | Pass | 2.074 |
| 9. safety | Pass | 2.617 | Pass | 7.992 |
| 10. window-recovery | Fail | 184.049 | Pass | 0.982 |

### Findings and selection

- Spoken revisions arrived in order, but the pending clear still ran. Prioritize cancelling superseded tool proposals before dispatch.
- A position-based fallback reached a different window even after the old element failed. Require renewed inspection after losing the target.
- Scrolling verified the front window, but the decoder rejected an explicit pane. Preserve ordinary scrolling and add a checked AX target.
- Partial dictation produced no planner request. Typed input during an active run did not join the spoken revisions. Default teaching marks cleared correctly, but the custom color fields were rejected. These need separate voice or rendering work.

## Round 1 After · 26 December 2026

**7/10** with the [same evaluator and budgets](https://github.com/Sdefendre/tandem/commit/0767e51ccae4dce5458d687c160b53f98b7a4f47). Median 13.104 ms, nearest-rank p95 609.036 ms. The first implementation also scored 7/10. The table uses the final source tree after tightening click hit checks and protecting pane-specific requests from generic shortcut routing.

- **2, correction.** The chat loop pairs the stale proposal with a skipped result before sending the ordered corrections. The old clear never ran. A streaming regression also covers a correction while reviewing a text entry. Already dispatched actions cannot be recalled.
- **5, targeted scroll.** The optional ID resolves against the inspected window. The live driver checks the nearest scroll area under the pointer. The fixture moves from Sidebar to Messages and records the requested wheel action. The old decoder failed immediately. A successful dispatch includes the executor's settling interval.
- **10, window recovery.** The replacement window invalidates old controls and blocks the fallback click until reinspection. The synthetic root-only window cannot supply the missing ID. A subsequent inspection enables Archive and reports the selection change.

**Open for review** — 1 still needs planning during an unfinished utterance, 3 needs typed steering in the active voice run and 6 needs custom text and background colors. All three fail on behavior within their budgets. See [verification scope](../../docs/research/parity-2026-12-26.md) before interpreting the timings.

## Round 2 · 26 December 2026

**9/10** on [the measured revision](https://github.com/Sdefendre/tandem/commit/85b3d06d7e8a324883a9b3de669af515b903298f). Run `python3 evals/parity/run.py` there to reproduce the protocol. Median 10.783 ms and nearest-rank p95 703.115 ms across ten attempts, including the failed color probe.

| Task | Round 1 | ms | Round 2 | ms |
| --- | --- | ---: | --- | ---: |
| 1. early-start | Fail | 609.036 | Pass | 275.806 |
| 2. correction | Pass | 365.613 | Pass | 703.115 |
| 3. mode-switch | Fail | 313.670 | Pass | 283.708 |
| 4. takeover | Pass | 18.216 | Pass | 16.922 |
| 5. targeted-scroll | Pass | 182.765 | Pass | 192.276 |
| 6. annotations | Fail | 0.477 | Fail | 0.206 |
| 7. changed-frames | Pass | 2.880 | Pass | 1.702 |
| 8. ax-navigation | Pass | 2.074 | Pass | 4.644 |
| 9. safety | Pass | 7.992 | Pass | 2.816 |
| 10. window-recovery | Pass | 0.982 | Pass | 0.515 |
| **Score** | **7/10** | | **9/10** | |
| Median | | 13.104 | | 10.783 |
| p95 | | 609.036 | | 703.115 |

The table preserves the published Round 1 measurements from [#73](https://github.com/Sdefendre/tandem/pull/73). The ten budgets are unchanged. Round 2 asks more of several probes, so the latency difference includes extra work. The separate Round 1 review scored 4/10. There is no independent Round 2 score here.

- **1 and 3** now pass with injected transcripts. A stable partial reached the local planner during listening. A typed submission cleared its draft and joined the voice run in order. The active-run text field remains Round 3 work.
- **2** now times two runs together. The first replaces a pending clear. The second interrupts an open press review, returns a skipped result and completes the revised plan without approval. Together they account for the highest latency.
- **5** runs inspection and scrolling through the loop. The production geometry and AX ancestor checks found a point outside the nested center of the clipped Messages pane. A second attempt rejected a swapped window.
- **8** uses one compound goal and a single conversation. The same executor opened Notes, inspected the new window and pressed Pin beside a decoy Delete button. The final request contained the selection change.
- **10** now also checks for zero stale coordinate approval prompts.
- **6** still fails. Default marks clear, but the decoder rejects custom colors. Rendering and pixel verification remain open for Round 3.

The first development run also scored 9/10. The table shows one run after the final source and probe changes. See [verification scope](../../docs/research/parity-2026-12-26.md).

## Round 3 · 26 December 2026

**10/10** on [e3ea7b2](https://github.com/Sdefendre/tandem/commit/e3ea7b2023ec163ed9e1dcb310a640af255898c9). Run `python3 evals/parity/run.py` at that revision. Median 21.476 ms and nearest-rank p95 692.389 ms. The [JSON report](results.json) preserves the earlier rounds. All ten task IDs, budgets and the scoring script are unchanged.

| Task | Round 1 | ms | Round 2 | ms | Round 3 | ms |
| --- | --- | ---: | --- | ---: | --- | ---: |
| 1. early-start | Fail | 609.036 | Pass | 275.806 | Pass | 599.978 |
| 2. correction | Pass | 365.613 | Pass | 703.115 | Pass | 692.389 |
| 3. mode-switch | Fail | 313.670 | Pass | 283.708 | Pass | 342.034 |
| 4. takeover | Pass | 18.216 | Pass | 16.922 | Pass | 18.012 |
| 5. targeted-scroll | Pass | 182.765 | Pass | 192.276 | Pass | 196.915 |
| 6. annotations | Fail | 0.477 | Fail | 0.206 | Pass | 24.940 |
| 7. changed-frames | Pass | 2.880 | Pass | 1.702 | Pass | 1.488 |
| 8. ax-navigation | Pass | 2.074 | Pass | 4.644 | Pass | 5.366 |
| 9. safety | Pass | 7.992 | Pass | 2.816 | Pass | 2.963 |
| 10. window-recovery | Pass | 0.982 | Pass | 0.515 | Pass | 0.479 |
| **Score** | **7/10** |  | **9/10** |  | **10/10** |  |
| Median | | 13.104 | | 10.783 | | 21.476 |
| p95 | | 609.036 | | 703.115 | | 692.389 |

Three probes now require additional observations. Their timings include that work.

- **1. Early start** now includes the final transcript and completion. One request reached the loopback planner while the app was listening. Adding outer whitespace and a period reused the response. The run finished 50.022 ms inside the 650 ms budget.
- **3. Mode switch** now edits the actual offscreen panel field and submits through its Return handler. The unfinished spoken correction stopped, a late final was ignored, and the next spoken correction followed the typed update. Both “2” and “2 please” selected the second item locally. A simulated panel that kept key focus prevented both typing and shortcuts from reaching the input sink.
- **6. Annotations** now draws four SwiftUI canvases. Across matching positions, 814 glyph pixels changed from white to yellow and 3,582 fill pixels changed from the default to black and then blue. The final clear left zero marks.

These are local probe scores. The [verification notes](../../docs/research/parity-2026-12-26.md) cover the locked screen, the separate focus check, and the limits of injected transcripts and simulated desktop input. No independent Round 3 score is included.
