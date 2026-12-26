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
