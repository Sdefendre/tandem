# Timing Tandem debug previews

Measured 2026-12-25 UTC on Apple silicon, macOS 27.4, Swift 6.4.4 (Command Line Tools), using main `1642400d` and two Swift jobs. The machine was under sustained load from other work. All runs here were sequential, with a private SwiftPM environment, local copies of cached SDK modules and all nine locked dependency revisions available locally. Git was restricted to the file transport. No model, desktop interaction or installed app was involved.

## Menu bar preview before building the CLI

The script packages two binaries. Building the entire package for a preview can also compile the CLI, MCP and their dependencies. With the app products ready but no CLI, the app-only invocation took **14.088 s**. The normal invocation immediately afterward took **350.778 s** and produced the CLI. Both produced the same ad-hoc signed bundle. This is one ordered comparison, a saving of **336.690 s** for this particular step.

To reproduce, start with an isolated checkout and a resolved package. Run from the root with the default ad-hoc identity, and use a new output folder for each run.

```sh
preview=$(mktemp -d)
swift build -c debug -j 2 --product TandemApp
swift build -c debug -j 2 --product TandemScript
test ! -e .build/debug/tandem
time env TANDEM_OUTPUT_DIR="$preview/app" scripts/bundle-app.sh debug --app-only
time env TANDEM_OUTPUT_DIR="$preview/full" scripts/bundle-app.sh debug
test -x .build/debug/tandem
diff -qr "$preview/app/Tandem.app" "$preview/full/Tandem.app"
codesign --verify --deep --strict "$preview/app/Tandem.app"
codesign --verify --deep --strict "$preview/full/Tandem.app"
```

The initial two product builds took 275.864 s and 8.546 s before the packaging comparison. SwiftPM still needs to resolve the package. The 24.9× ratio applies only to the packaging step in the indicated cache state. If a full build is already available, the extra product invocation can add time.

## Repackaging an unchanged debug build

After the full build and tests, I timed five pairs using a new output directory for every invocation. I reversed the order on pairs 2 and 4. Timings include staging, plist lint, ad-hoc signing and signature verification.

| Debug bundle | 1 | 2 | 3 | 4 | 5 | Median |
|---|---:|---:|---:|---:|---:|---:|
| Default, seconds | 6.9504 | 8.1853 | 7.3572 | 6.6484 | 6.9120 | 6.9504 |
| `--skip-build`, seconds | 0.1728 | 0.1608 | 0.1768 | 0.1514 | 0.1662 | 0.1662 |

Reusing the existing binaries saved 6.7842 s per median invocation (41.8×). All four files in each bundle matched the reference in relative path, mode and bytes. Strict signature verification passed. An unchanged rerun created no backup. One additional `--app-only` run took 8.212 s on the fully built checkout, slower than the default median. Choose that mode when avoiding unrelated compilation.

To repeat a single pair after a successful `swift build -j 2` and `swift test -j 2`, leave sources and settings unchanged.

```sh
preview=$(mktemp -d)
time env TANDEM_OUTPUT_DIR="$preview/full" scripts/bundle-app.sh debug
time env TANDEM_OUTPUT_DIR="$preview/reuse" scripts/bundle-app.sh debug --skip-build
diff -qr "$preview/full/Tandem.app" "$preview/reuse/Tandem.app"
codesign --verify --deep --strict "$preview/reuse/Tandem.app"
```

Eleven negative cases covered unknown or conflicting arguments, release reuse, missing binaries and newer inputs. The guard checks timestamps. It cannot prove that binaries match the source, the compiler settings or the toolchain. Use a regular build after edits, switching branches, restoring files or changing flags. Keep the normal verification sequence for CI and release preparation. Release configurations, developer identities, macOS grants and app launches were not tested.

## Repeating the same filtered tests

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
