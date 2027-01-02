# Contributing to Tandem

Tandem is a Swift 6 menu bar app and CLI. Speak or type a task and follow each step as the agent drives your Mac. The pill at the top of the screen and element callouts are inspired by the Skydive concept video.

Start with the [local build and Qwen setup](README.md#run-locally). It includes the tested llama-server command, exact model file, an optional OpenAI-compatible provider path and a workaround for missing Swift Testing macros.

## Where to start

| Area | Useful files | What helps |
| --- | --- | --- |
| UI | `Sources/TandemApp/Panel.swift`, `Callout.swift`, `HotKey.swift` | Improve keyboard access, readability and behavior across displays. |
| Voice input | `Sources/TandemCore/Speech.swift`, `SpeechEndpoint.swift`, `Corrections.swift`, `Sources/TandemApp/AppModel.swift` | Test silence, final transcripts, corrections during a run and cancellation. |
| Model integrations | `Sources/TandemCore/ChatPlanner.swift` | Add a sanitized response fixture and verify that malformed calls cannot run and that multiple calls stay in order. |
| Tool drivers | `Sources/TandemCore/Tools.swift`, `Contracts.swift`, `MacExecutor.swift` | Keep decoding, execution, approval and the visible trail in sync. |
| Tests | `Tests/TandemCoreTests/`, `Tests/TandemAppTests/` | Cover cancellation, stale UI targets, permission failures or tree pruning without accessing personal data. |

Pick a [first contribution](https://github.com/Sdefendre/tandem/issues/1) or propose a focused improvement. Keep each change small enough to review independently.

## Keep the docs current

When a change affects setup, controls, permissions or defaults, update the [README](README.md) in the same change. Update the [live vision guide](docs/live-vision.md) when capture or review behavior changes. Record measured results in a dated note under `docs/research/` with reproduction steps, environment and any untested stages. Keep historical results tied to the build that produced them.

## Verify a change

From the repository root, run the same checks as CI. [AGENTS.md](AGENTS.md) has the command map and the boundaries for automated changes.

```sh
swift build
swift test
scripts/bundle-app.sh debug
```

If you already have an authorized ad-hoc build, run `TANDEM_OUTPUT_DIR="$PWD/dist/preview" scripts/bundle-app.sh debug` for the bundling step and open `dist/preview/Tandem.app`. This preserves the installed copy. See [permissions](README.md#permissions) for signing and reauthorization.

For bundle script changes, run `scripts/test-app-only.sh` to [compare the two signed previews](docs/research/app-only-2026-12-25.md) in temporary directories. Start in a checkout without the debug CLI to also verify that `--app-only` leaves it unbuilt.

Run `scripts/test-bundle-guards.sh` to check argument errors and stale or missing products in a disposable directory. See the [debug packaging measurements](docs/research/reuse-debug-2026-12-25.md) for the signed bundle comparison.

### Focused checks while editing

Run one SwiftPM command at a time per build directory. On a busy Mac, start with `-j 2` and queue additional worktrees. When checking multiple suites with the same build flags and environment, combine their filters in one invocation so SwiftPM plans and builds once.

```sh
swift test -j 2 --filter 'SpeechEndpointTests|PanelTests'
```

Keep runs separate when fixtures, permissions or environment variables differ. In a [warm-build comparison](docs/research/focused-tests-2026-12-25.md), the combined command ran the same tests and used about half the CPU time. Run the full checks above before submitting.

To [repeat a focused check](docs/research/repeat-tests-2026-12-25.md) after a successful run, reuse the test binaries only if the checkout, build flags and toolchain are unchanged.

```sh
swift test -j 2 --skip-build --filter 'StreamingPlannerTests|ChatStreamTests|LoopTests'
```

Omit `--skip-build` after any change so SwiftPM rebuilds the affected tests.

### Interactive checks

For a visual or automation change, launch the bundle and use an unlocked desktop with disposable content. Grant only the required permissions yourself in System Settings. Never automate a consent prompt. Check that rejecting a sensitive action leaves the target untouched and that Stop interrupts the run.

Panel and run tests in `Tests/TandemAppTests/CorrectionFlowTests.swift` use a loopback provider that offers only `wait`. To redraw the panel evidence, set `TANDEM_RENDER_EVIDENCE` to an output folder and run `swift test --filter renderPanelWithCorrections`. A panel appears briefly on screen.

For voice or vision changes, use the [desktop checks](docs/research/desktop-check-2026-12-16.md). Report separately whether you used synthesized audio, injected transcripts, a physical microphone or a live window.

Describe what you changed, your macOS and Swift versions, tests run, model used and any missing permissions. Distinguish a successful tool call from an observed outcome. Review screenshots and logs for private data. Keep keys out of commits, examples, logs and issue reports.
