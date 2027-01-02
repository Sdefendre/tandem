# Working in Tandem

Tandem is a Swift 6 package: a menu bar app (`TandemApp`), a CLI and MCP server (`tandem`), and the shared `TandemCore` library. It lets a local model drive the Mac through Accessibility, with local redaction and explicit approval. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the change checklist and [README.md](README.md) for setup, permissions and provider options.

## Commands

Run these from the repository root. All three must pass before a change is ready.

```sh
swift build -j 4
swift test -j 4
TANDEM_OUTPUT_DIR="$(mktemp -d)" scripts/bundle-app.sh debug
```

For the same sequence under one checkout lock, run `python3 scripts/agent-check.py verify`. This uses the resolved dependency versions, clears inherited `TANDEM_*` overrides and removes the temporary debug bundle on exit.

One focused suite while editing. Combine filters in one invocation so SwiftPM plans once.

```sh
swift test -j 4 --filter 'SpeechEndpointTests|PanelTests'
```

`python3 scripts/agent-check.py build` and `python3 scripts/agent-check.py test` wrap the same commands, serialize concurrent runs in one checkout with a lock, and retry once when the Command Line Tools `TestingMacros` plugin is missing. Use them when several agents share a checkout.

Do not launch the bundled app against the real desktop, replace the installed copy, change permissions or signing, or enable opt-in live tests (`TANDEM_*_E2E`, `TANDEM_VISUAL_PROBE`, `TANDEM_RUN_PARITY_EVAL`) unless a person asks for that specific check. `TANDEM_OUTPUT_DIR` above keeps every bundle in a temporary directory.

## Boundaries

Always:
- Keep the redaction (`SecretRedactor`) and action-safety (`Policy`, approvals, target re-checks) behavior at least as strict as it is now.
- Add a regression test for a bug fix, and confirm it fails without the fix.
- Run one SwiftPM command at a time per build directory, at most two builds at once across worktrees.

Ask first:
- Any change to what reaches a provider, what an approval discloses, or which actions run without review.
- New dependencies, new CI steps, or a raised toolchain requirement.

Never:
- Commit keys, personal data, window text or screenshots from a real desktop.
- Weaken or skip a check to make a test pass.

## Map

| Area | Files |
| --- | --- |
| Agent loop, approvals, events | `Sources/TandemCore/AgentLoop.swift`, `Contracts.swift`, `ActionReview.swift` |
| Planner and provider transport | `Sources/TandemCore/ChatPlanner.swift`, `ChatStream.swift`, `SpeculativePlan.swift`, `DecisionRouter.swift` |
| Accessibility reads, diffs, executor | `Sources/TandemCore/UITree.swift`, `UIDiff.swift`, `AXLiveCache.swift`, `MacExecutor.swift` |
| Local shortcuts | `Sources/TandemCore/LocalCommandRouter.swift`, `LocalLaunchRouter.swift`, `QuickMath.swift` |
| Redaction | `Sources/TandemCore/SecretRedactor.swift` |
| Live window vision | `Sources/TandemCore/LiveObservation.swift`, `LiveFrame.swift`, `Input.swift` |
| App UI | `Sources/TandemApp/` |
| CLI and MCP | `Sources/TandemCLI/`, `Sources/TandemMCP/`, `Sources/TandemCore/ToolHost.swift` |

Tests live in `Tests/TandemCoreTests/` (pure logic and fixtures), `Tests/TandemAppTests/` (panel, dictation and launcher flows with a loopback provider) and `Tests/TandemMCPTests/` (stdio and shutdown).

`evals/agent-checks/SKILL.md` is the on-demand skill for build and test requests. Read it when a task is only "build this" or "run these tests".

## Definition of done

- The three commands above pass, and the focused suites that cover the change ran.
- A behavior change updates `README.md`, and a capture or review change updates `docs/live-vision.md`.
- Measured results go in a dated note under `docs/research/` with environment, reproduction steps and untested stages.
- The pull request says what was verified and what was not.
