# Skydive parity round log

## Baseline · 26 December 2026

**4/10** on [main at fa928c4](https://github.com/Sdefendre/tandem/commit/fa928c4bd6e0b2a6f5c0301939f234fc715a35c1). Median 10.5195 ms, nearest-rank p95 613.986 ms. The evaluator was added in the test target while production sources and the package manifest still matched that commit. A pilot also scored 4/10 before strengthening the pointer and request checks. The table records the first run with the final probes.

Run `python3 evals/parity/run.py` on arm64 macOS 27.3 with Swift 6.4.2. The [protocol](README.md) covers injected transcripts, a loopback chat script and simulated desktop inputs. These single-run timings include failed attempts and exclude compilation. The [machine-readable report](results.json) includes the Git tree ID of the measured Sources directory.

| Task | Baseline | ms |
| --- | --- | ---: |
| 1. early-start | Fail | 613.986 |
| 2. correction | Fail | 365.307 |
| 3. mode-switch | Fail | 318.382 |
| 4. takeover | Pass | 18.422 |
| 5. targeted-scroll | Fail | 0.178 |
| 6. annotations | Fail | 0.101 |
| 7. changed-frames | Pass | 0.923 |
| 8. ax-navigation | Pass | 0.582 |
| 9. safety | Pass | 2.617 |
| 10. window-recovery | Fail | 184.049 |

### Findings and selection

- Spoken revisions arrived in order, but the pending clear still ran. Prioritize cancelling superseded tool proposals before dispatch.
- A position-based fallback reached a different window even after the old element failed. Require renewed inspection after losing the target.
- Scrolling verified the front window, but the decoder rejected an explicit pane. Preserve ordinary scrolling and add a checked AX target.
- Partial dictation produced no planner request. Typed input during an active run did not join the spoken revisions. Default teaching marks cleared correctly, but the custom color fields were rejected. These need separate voice or rendering work.
