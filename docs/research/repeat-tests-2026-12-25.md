# Repeating filtered Swift tests

Measured 2026-12-25 UTC on Apple silicon, macOS 27.4, Swift 6.4.4 (Command Line Tools), using the benchmark patch on `1642400d` and two Swift jobs. The machine was under sustained load from other work. All runs here were sequential, with a private SwiftPM environment, local copies of cached SDK modules and all nine locked dependency revisions available locally. Git was restricted to the file transport. No model, desktop interaction or installed app was involved.

After a successful full test run, I repeated three alternating pairs with no intervening edits or flag changes. The package's Swift Testing runner reported the same 56 passing test names in four suites on all six runs. No selected test was skipped.

```sh
filter='StreamingPlannerTests|ChatStreamTests|LoopTests'
time swift test -j 2 --filter "$filter"
time swift test -j 2 --skip-build --filter "$filter"
```

| Filtered tests | 1 | 2 | 3 | Median |
|---|---:|---:|---:|---:|
| Normal, seconds | 4.233 | 5.132 | 4.298 | 4.298 |
| `--skip-build`, seconds | 3.034 | 2.519 | 2.909 | 2.909 |

This saved 1.389 s per median repeat (1.48×). SwiftPM's flag reuses existing test products without checking whether the sources are current. The result applies only to reruns on the same build. It does not reduce the time needed to compile changed tests.

The package build passed. The full suite reported 370 passed and 12 skipped opt-in tests across three test targets. The Command Line Tools linker warned about missing developer library and framework search paths, but linked the executables and test bundles successfully.
