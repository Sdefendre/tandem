# Combining focused Swift test runs · December 25, 2026 UTC

The two suites used the same environment and already-built package. One invocation saved an average of 6.78 CPU seconds (51.7%) and 7.96 elapsed seconds. In each comparison, the combined run matched the separate runs by test name and result, including 13 passes and four opt-in skips. Those statuses also matched the full suite.

| Order | Separate CPU seconds | Combined CPU seconds | Separate elapsed seconds | Combined elapsed seconds |
|---|---:|---:|---:|---:|
| Separate first | 13.38 | 6.56 | 14.13 | 6.36 |
| Combined first | 12.83 | 6.09 | 13.51 | 5.36 |

The maximum RSS reported by macOS `time` was about 182 MiB for the larger of the separate commands and 184–185 MiB for the combined command. Sampled process-tree RSS varied in both directions. This is a CPU saving with no clear reduction in peak memory.

## Reproduce

On a shared 12-core M4 Pro with 24 GiB, macOS 27.4, Command Line Tools and Apple Swift 6.4.4, I used the default Swift Build engine and the pinned packages at `1642400d`. The first full run passed 370 tests with 12 opt-in skips. The six measured commands ran serially, in one worktree, without source changes, external providers or opt-in fixtures. Other builds were active on the Mac. The small sample does not predict CI or clean-build timing.

```sh
set -eu
unset TANDEM_AUDIO_FIXTURE TANDEM_LOCAL_E2E
swift test -j 2
separate_suites() {
    /usr/bin/time -lp swift test -j 2 --filter SpeechEndpointTests
    /usr/bin/time -lp swift test -j 2 --filter PanelTests
}
combined_suites() {
    /usr/bin/time -lp swift test -j 2 --filter 'SpeechEndpointTests|PanelTests'
}
separate_suites
combined_suites
combined_suites
separate_suites
```

For each command add `user` and `sys` for CPU time and take `real` for elapsed time. Sum the two separate commands within a pair. Compare the names and statuses of all completed and skipped tests, including the case of no matching tests. Preserve separate invocations when a fixture, environment or isolation requirement changes. The combined command still checks for source changes and does not replace full validation.
