# Repackaging an unchanged debug build

Measured 2026-12-25 UTC on Apple silicon, macOS 27.4, Swift 6.4.4 (Command Line Tools), using the benchmark patch on `1642400d` and two Swift jobs. The machine was under sustained load from other work. All runs here were sequential, with a private SwiftPM environment, local copies of cached SDK modules and all nine locked dependency revisions available locally. Git was restricted to the file transport. No model, desktop interaction or installed app was involved.

After the full build and tests, I timed five pairs using a new output directory for every invocation. I reversed the order on pairs 2 and 4. Timings include staging, plist lint, ad-hoc signing and signature verification.

| Debug bundle | 1 | 2 | 3 | 4 | 5 | Median |
|---|---:|---:|---:|---:|---:|---:|
| Default, seconds | 6.9504 | 8.1853 | 7.3572 | 6.6484 | 6.9120 | 6.9504 |
| `--skip-build`, seconds | 0.1728 | 0.1608 | 0.1768 | 0.1514 | 0.1662 | 0.1662 |

Reusing the existing binaries saved 6.7842 s per median invocation (41.8×). All four files in each bundle matched the reference in relative path, mode and bytes. Strict signature verification passed. An unchanged rerun created no backup.

To repeat a single pair after a successful `swift build -j 2` and `swift test -j 2`, leave sources and settings unchanged.

```sh
preview=$(mktemp -d)
time env TANDEM_OUTPUT_DIR="$preview/full" scripts/bundle-app.sh debug
time env TANDEM_OUTPUT_DIR="$preview/reuse" scripts/bundle-app.sh debug --skip-build
diff -qr "$preview/full/Tandem.app" "$preview/reuse/Tandem.app"
codesign --verify --deep --strict "$preview/reuse/Tandem.app"
```

Eleven negative cases covered unknown or conflicting arguments, release reuse, missing binaries and newer inputs. The guard checks timestamps. It cannot prove that binaries match the source, the compiler settings or the toolchain. Use a regular build after edits, switching branches, restoring files or changing flags. Keep the normal verification sequence for CI and release preparation. Release configurations, developer identities, macOS grants and app launches were not tested.
