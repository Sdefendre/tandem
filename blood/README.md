# Tandem in Blood

This is an experimental, partial port of [Tandem](../README.md) for Apple Silicon and macOS 15+. The Swift targets at `914c8f9c4e6c890839d5c58e72975cb76c607abe` remain the behavioral reference. The Blood app, CLI, MCP server and script helper can be built and run independently of Swift. The app is a local development bundle with its own identifier. There is no installer, distribution signing or release integration here.

- [Build and run](#build-and-run)
- [Entry points and native boundary](#entry-points-and-native-boundary)
- [Safety and limitations](#safety-and-limitations)
- [Verification](#verification) and [recorded command output](VERIFICATION.md)
- [Source mapping](#source-mapping) and [test mapping](#test-mapping)

## Build and run

Install Xcode or the Command Line Tools. The compiler used here is [Blood v0.0.24](https://github.com/anomalyco/blood/releases/tag/v0.0.24). From the repository root, install the SDK locally and leave `std-store` next to `blood`.

```sh
set -eu
sdk="$PWD/.build/blood-sdk"
mkdir -p "$sdk" "$PWD/.build/tmp"
(
  cd "$sdk"
  url=https://github.com/anomalyco/blood/releases/download/v0.0.24
  archive=blood-0.0.24-macos-arm64.tar.gz
  curl -fsSLO "$url/$archive"
  curl -fsSLO "$url/SHA256SUMS.txt"
  awk -v file="$archive" '$2 == file {print}' SHA256SUMS.txt | shasum -a 256 -c -
  tar -xzf "$archive"
)
export PATH="$sdk:$PATH" TMPDIR="$PWD/.build/tmp" MACOSX_DEPLOYMENT_TARGET=15.0
cd blood
blood --version
blood pkg lock
blood check --all-errors
blood test
blood build
blood build --release
./build-app.sh
```

The default build writes `blood/tandem`. [build-app.sh](build-app.sh) builds all three release executables under `../.build`, places the helper next to both hosts and runs hidden app startup. The following commands run from this directory.

```sh
../.build/tandem-blood --help
../.build/tandem-blood --permissions
../.build/tandem-blood --list-tools
../.build/tandem-blood mcp --tools list_apps,wait
```

The MCP command waits for newline-delimited JSON-RPC on stdin. A client sends `initialize` and `notifications/initialized` before `tools/list` or `tools/call`. The default catalog exposes 17 tools. `--vision` adds `screenshot`, and `done` is reserved for the planner. Restrict access with `--tools`. Include `get_ui_tree` when operating on inspected controls. The CLI emits JSON event lines on stdout and sends interactive review and final text to the terminal. `--timings` reports total time.

Use `open "../.build/Tandem Blood.app"` to launch the app. Enter a task, or choose **Dictate**, review the draft and press **Run**. Try `What is 18 plus 4?` offline. **Correct** queues steering during a request. **Stop and revise** restores the goal and warns that earlier actions may already have run. The panel and HUD both have Stop buttons. Control-Option-Space toggles the panel when idle and dictation while running, if Carbon acquired the shortcut. Two Escape presses within one second request a stop. Global Escape monitoring depends on Accessibility access at startup. Closing the panel ends this preview process.

The default provider is `http://127.0.0.1:18642/v1` with `Qwen3-1.7B-Q4_K_M`. No model server is bundled. The CLI accepts `--base-url`, `--model`, `--key-env NAME`, `--no-stream`, `--instructions`, `--timeout` and `--max-steps`. Provide a variable **name** only. In the app use **Key…** for a separate Keychain entry scoped to the endpoint. **Guide** restricts tools to observation, waiting and visual guidance. **Vision** and **Speak reply** default off. Settings are session-local.

The optional CLI flag `--decision-key-env NAME` allows Gemini Decision 2 to classify a redacted goal after local routing misses. It makes a separate request to Google even when the chat provider is local. It sends no history, screen payload or custom instructions. Without this flag that route is disabled. A qualifying response only selects a phrase to resolve locally. The normal allowlist and review policy still apply.

## Entry points and native boundary

[package.blood](package.blood) links the Objective-C files with ARC and the system frameworks. The package has no third-party Blood dependencies. Its namespaces share source and use separate entry points.

| Module | Files | Responsibility |
|---|---|---|
| Core | [contracts](src/contracts.blood), [catalog](src/catalog.blood), [tools](src/tools.blood), [annotations](src/annotations.blood), [policy](src/policy.blood), [redaction](src/redaction.blood) | Contracts, schemas, validation, masking and review policy |
| Planning and execution | [agent](src/agent.blood), [host](src/host.blood), [planner](src/planner.blood), [stream](src/stream.blood), [attempts](src/attempts.blood), [corrections](src/corrections.blood) | Step loop, action evidence, approval, supersession, retry guards, Chat Completions and SSE |
| Local interpretation | [routing](src/routing.blood), [routes](src/routes.blood), [decision](src/decision.blood), [targets](src/targets.blood), [launcher](src/launcher.blood) | Common actions and aliases, optional classification, control matching, app selection and arithmetic |
| Observation and voice | [tree](src/tree.blood), [diff](src/diff.blood), [frames](src/frames.blood), [speech](src/speech.blood), [replies](src/replies.blood) | Pruning, change summaries, frame selection, speech endpoint and spoken text |
| Desktop | [native](src/native.blood), [desktop](src/desktop.blood), [keys](src/keys.blood), [overlay](src/overlay.blood) | Bridge declarations, HTTP transport policy, native dispatch and mark positioning |
| CLI and MCP | [main](src/main.blood), [cli](src/cli.blood), [mcp](src/mcp.blood) | `tandem.main` dispatches CLI goals or the serialized MCP stdio server |
| App | [app](src/app.blood) | `tandem.app.main` provides the panel front end and coordinates the model, voice, capabilities and Keychain |
| Script | [script](src/script.blood) | `tandem.script.main` reads AppleScript from stdin and returns bounded, redacted output |

The Blood services `Planner`, `Desktop` and `Front` isolate the agent loop from UI and transport. `Bridge` and `Panel` are extern services. Calls use fixed-width scalars or byte slices, with length-checked replies copied from a single-consumer native buffer. The app runs serially on the main thread and pumps events during waits. The native layer owns macOS objects, AppKit rendering, OS callbacks, process management, AX reference identity and event posting.

| Native implementation | Connected APIs |
|---|---|
| [bridge.h](native/bridge.h), [bridge.m](native/bridge.m) | Reply buffer, signals, stdin hangup checks, run loop and permission preflights |
| [transport.m](native/transport.m) | Ephemeral NSURLSession, HTTP status and bytes, SSE lines, redirect refusal |
| [workspace.m](native/workspace.m) | NSWorkspace, app discovery, folder and temporary note actions, TTY and AppKit approval |
| [accessibility.m](native/accessibility.m) | AX tree and retained references, hit checks, AXPress and AXValue, CGEvent text, keys, clicks and wheel events |
| [capture.m](native/capture.m), [overlay.m](native/overlay.m) | ScreenCaptureKit still capture, AX masks, JPEG conversion, nonactivating highlights and teaching marks |
| [app.m](native/app.m) | NSPanel, HUD, menu-bar button, Carbon shortcut, Escape monitors, draft, corrections and action trail |
| [speech.m](native/speech.m), [keychain.m](native/keychain.m) | On-device SFSpeechRecognizer, AVAudioEngine levels, AVSpeechSynthesizer and Security.framework |
| [script.m](native/script.m) | NSTask with a separate helper and empty environment, NSAppleScript in the helper |

## Safety and limitations

- The agent checks permissions, current target, deadline, corrections and approval before dispatch. External MCP changes and sensitive reads require review. Tool annotations are metadata only. CLI approval requires interactive stdin and stderr. AppKit review defaults to Deny and requires a delayed mouse click. This check filters events from this process and cannot authenticate a person against every other automation tool.
- IDs refer to the most recent inspected window. A desktop action invalidates the inspection. Clicks require a current matching AX hit and retained geometry on the main display. Scrolling uses the existing pointer over the verified window or pane. A posted event alone does not prove a UI change.
- **Treat screenshots as sensitive.** Still capture requires Vision, inspection, review, Screen Recording and a unique matching window entirely on the main display. It masks AX-exposed text regions before and after capture. Text inside images, canvases and content missing from AX may remain visible. There is no OCR guarantee. Text redaction is pattern-based and can miss unfamiliar or fragmented secrets. Keep Vision off for sensitive work.
- AppleScript is powerful and runs with your privileges. Inspect the entire script before allowing it. The separate helper provides process isolation and runs without a sandbox. Missing helpers, inaccessible windows, refused permissions and uncertain captures return failures. Stop cannot undo completed actions. A blocked native call may delay cancellation.
- `--live-vision`, live options and `vision-bench` return unsupported errors. Frame selection and Voice Arrows parsing have isolated tests only. There is no live capture stream, continuous arrow mode, AX observer cache, speculation, dictation preload, nearby spelling, clipboard history, saved routines, full settings or permission wizard. Initial voice input uses on-device recognition and an editable draft. Corrections are manually submitted. Ambiguous controls lack the Swift interactive target prompt.
- The MCP implementation processes one message at a time. An in-flight method cannot be cancelled by a queued `notifications/cancelled` message. EOF and process signals are checked during native work. The Swift SDK's concurrent request handling and forced-exit watchdog are absent.

## Verification

Run [verify.sh](verify.sh) from this directory with the SDK on PATH and Python 3 available. It runs the Blood checks and builds, native release tests, app smoke, loopback HTTP, real stdio, shutdown checks, synthetic JPEG masking, AppleScript arithmetic, permission field validation and a hidden AppKit panel harness. If the Swift debug CLI is present, [reference.py](tests/reference.py) also compares tool metadata between the two executables. See [VERIFICATION.md](VERIFICATION.md) for the commands, output, skipped Swift cases and lint findings.

The Swift baseline has **464 tests** across three targets, with **448 passed, 16 skipped and zero failures**. The Blood suite has **135 passing tests**. Python and Objective-C integration checks are separate. Several Blood tests group multiple Swift inputs, and some are new regressions. Those totals cannot be converted into a one-to-one coverage percentage.

The tables below cover every file under `Sources` and `Tests`. **Ported** means the listed behavior or all test scenarios for that file were translated. **Partial** means the named subset works or has targeted tests. **Not ported** identifies a gap. A test mapping with a native or Python path identifies a separate integration check. A mapping never establishes live desktop parity. Swift counts are test declarations, excluding parameter repetitions. The loopback helper declares zero tests.

Across 58 Swift source files, 3 are marked ported, 44 partial and 11 not ported. Across 39 test and fixture files, 4 are marked ported, 24 partial and 11 not ported. Those three test-file groups contain 14, 387 and 63 Swift test declarations respectively. The middle group includes both translated and outstanding scenarios.

## Source mapping

### TandemApp

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [AppModel.swift](../Sources/TandemApp/AppModel.swift) | [app.blood](src/app.blood), [corrections.blood](src/corrections.blood), [agent.blood](src/agent.blood), [app.m](native/app.m) | partial | Session, stop, revise, dictation and scoped history. No speculative or preloaded plans. |
| [Callout.swift](../Sources/TandemApp/Callout.swift) | [overlay.blood](src/overlay.blood), [overlay.m](native/overlay.m) | partial | Noninteractive highlight. Different drawing and fade behavior. |
| [ClipHistory.swift](../Sources/TandemApp/ClipHistory.swift) | — | not ported | No clipboard monitoring or retained clips. |
| [HotKey.swift](../Sources/TandemApp/HotKey.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Fixed Carbon binding, Escape monitors and error notices. No shortcut recorder or rebinding. |
| [Launcher.swift](../Sources/TandemApp/Launcher.swift) | [launcher.blood](src/launcher.blood), [workspace.m](native/workspace.m) | partial | Installed and running app names, exact and fuzzy ranking. No learned ranks or routines. |
| [LauncherExecution.swift](../Sources/TandemApp/LauncherExecution.swift) | [launcher.blood](src/launcher.blood), [app.blood](src/app.blood), [agent.blood](src/agent.blood), [workspace.m](native/workspace.m) | partial | Chosen app or standard folder goes through the host. No user routines. |
| [LauncherSettings.swift](../Sources/TandemApp/LauncherSettings.swift) | — | not ported | No launcher preferences or custom actions. |
| [LauncherView.swift](../Sources/TandemApp/LauncherView.swift) | [app.blood](src/app.blood), [workspace.m](native/workspace.m) | partial | Modal app chooser. No live search list. |
| [Panel.swift](../Sources/TandemApp/Panel.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Nonactivating panel, HUD, trail, corrections and Stop. Different layout and focus behavior. |
| [PermissionsView.swift](../Sources/TandemApp/PermissionsView.swift) | — | not ported | CLI reports permission state. No in-app permission checklist. |
| [QuickMath.swift](../Sources/TandemApp/QuickMath.swift) | [launcher.blood](src/launcher.blood) | partial | Two operands and selected distance, mass and temperature units only. |
| [SettingsView.swift](../Sources/TandemApp/SettingsView.swift) | [app.blood](src/app.blood), [app.m](native/app.m), [keychain.m](native/keychain.m) | partial | Per-session provider, model, key, Guide, Vision and speech. No full saved preferences UI. |
| [TandemApp.swift](../Sources/TandemApp/TandemApp.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Accessory app with menu-bar control. Closing the request window exits. |
| [TargetPrompt.swift](../Sources/TandemApp/TargetPrompt.swift) | — | not ported | No spoken control disambiguation sheet. The installed-app chooser serves a different purpose. |

### TandemCLI

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [CLI.swift](../Sources/TandemCLI/CLI.swift) | [main.blood](src/main.blood), [cli.blood](src/cli.blood) | partial | Goal runner, JSON events, permissions, tool listing and MCP. Total timing only. Live vision and benchmark flags fail. |

### TandemCore

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [AXLiveCache.swift](../Sources/TandemCore/AXLiveCache.swift) | — | not ported | Fresh AX snapshots replace observer-driven invalidation. |
| [ActionReview.swift](../Sources/TandemCore/ActionReview.swift) | [policy.blood](src/policy.blood), [host.blood](src/host.blood), [workspace.m](native/workspace.m) | partial | Visible controls, target and arguments, disclosure and decline. Different dialog copy and mouse confirmation. |
| [AgentLoop.swift](../Sources/TandemCore/AgentLoop.swift) | [agent.blood](src/agent.blood), [host.blood](src/host.blood), [attempts.blood](src/attempts.blood), [corrections.blood](src/corrections.blood) | partial | Steps, deadlines, local paths, steering, evidence and duplicate guards. No live observation loop or speculation. |
| [AnnotationOverlay.swift](../Sources/TandemCore/AnnotationOverlay.swift) | [overlay.blood](src/overlay.blood), [overlay.m](native/overlay.m) | partial | Native marks and transient highlight. No full Swift rendering or display parity check. |
| [AnnotationTools.swift](../Sources/TandemCore/AnnotationTools.swift) | [annotations.blood](src/annotations.blood), [tools.blood](src/tools.blood), [catalog.blood](src/catalog.blood) | ported | Mark schema, validation, limits and replacement semantics. |
| [Annotations.swift](../Sources/TandemCore/Annotations.swift) | [annotations.blood](src/annotations.blood), [overlay.blood](src/overlay.blood) | partial | Coordinate and ID-based circles, arrows, labels and colors. Layout and text metrics differ. |
| [ChatPlanner.swift](../Sources/TandemCore/ChatPlanner.swift) | [planner.blood](src/planner.blood), [stream.blood](src/stream.blood), [native.blood](src/native.blood), [transport.m](native/transport.m) | partial | Chat Completions, streaming, fallback, compaction and one-turn JPEG. No continuous observation or speculative reuse. |
| [ChatStream.swift](../Sources/TandemCore/ChatStream.swift) | [stream.blood](src/stream.blood) | partial | Strict single call and final-frame parsing. Rejects multiple calls and incomplete streams. |
| [ClipTarget.swift](../Sources/TandemCore/ClipTarget.swift) | — | not ported | No clip insertion or selected-text replacement path. |
| [Contracts.swift](../Sources/TandemCore/Contracts.swift) | [contracts.blood](src/contracts.blood), [host.blood](src/host.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood) | partial | Settings, capabilities and service contracts. No complete persisted settings migration or live options. |
| [Conversation.swift](../Sources/TandemCore/Conversation.swift) | [corrections.blood](src/corrections.blood), [app.blood](src/app.blood) | partial | Bounded recent whole turns. In-memory context is reset on provider or capability changes. |
| [Corrections.swift](../Sources/TandemCore/Corrections.swift) | [corrections.blood](src/corrections.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood) | partial | Queue, folding, withdrawal, draft recovery. Discard by ID is tested but has no panel control. |
| [DecisionRouter.swift](../Sources/TandemCore/DecisionRouter.swift) | [decision.blood](src/decision.blood), [routing.blood](src/routing.blood), [native.blood](src/native.blood), [transport.m](native/transport.m) | partial | Opt-in Gemini routing from the CLI, fixed vocabulary and local resolution. No automatic environment lookup or app toggle. |
| [DictationPreload.swift](../Sources/TandemCore/DictationPreload.swift) | — | not ported | No context capture during dictation. |
| [FrameSelection.swift](../Sources/TandemCore/FrameSelection.swift) | [frames.blood](src/frames.blood) | ported | Even dimensions, tiled luma threshold and freshness. Pure functions only, no live producer. |
| [Input.swift](../Sources/TandemCore/Input.swift) | [desktop.blood](src/desktop.blood), [keys.blood](src/keys.blood), [accessibility.m](native/accessibility.m) | partial | US key map, targeted keyboard, Unicode text, click and wheel dispatch. No automatic pointer movement. |
| [Keychain.swift](../Sources/TandemCore/Keychain.swift) | [app.blood](src/app.blood), [keychain.m](native/keychain.m) | partial | Read, save and delete per endpoint using an isolated service. No existing account migration. |
| [LiveFrame.swift](../Sources/TandemCore/LiveFrame.swift) | [frames.blood](src/frames.blood), [capture.m](native/capture.m) | partial | Frame sizing and one still JPEG. No continuous frame encoding. |
| [LiveObservation.swift](../Sources/TandemCore/LiveObservation.swift) | — | not ported | No window stream, refresh scheduling or live session lifecycle. |
| [LocalCommandRouter.swift](../Sources/TandemCore/LocalCommandRouter.swift) | [routing.blood](src/routing.blood), [routes.blood](src/routes.blood), [targets.blood](src/targets.blood) | partial | Polite launches, shortcuts, scroll, repeat and press. Smaller phrase set and no interactive AX choice. |
| [LocalLaunchRouter.swift](../Sources/TandemCore/LocalLaunchRouter.swift) | [routing.blood](src/routing.blood), [routes.blood](src/routes.blood), [launcher.blood](src/launcher.blood) | partial | Common aliases, installed apps and standard folders. Catalog choices are app-only. |
| [MacExecutor.swift](../Sources/TandemCore/MacExecutor.swift) | [desktop.blood](src/desktop.blood), [attempts.blood](src/attempts.blood), [native.blood](src/native.blood), [accessibility.m](native/accessibility.m), [workspace.m](native/workspace.m), [capture.m](native/capture.m) | partial | Desktop adapter with fresh inspection, target checks and change observations. No AX observer cache. |
| [NearbySpelling.swift](../Sources/TandemCore/NearbySpelling.swift) | — | not ported | No nearby text collection or spelling hints. |
| [Permissions.swift](../Sources/TandemCore/Permissions.swift) | [cli.blood](src/cli.blood), [bridge.m](native/bridge.m) | ported | CLI emits all six permission status fields. App permission requests are tracked separately. |
| [PointerTargets.swift](../Sources/TandemCore/PointerTargets.swift) | [desktop.blood](src/desktop.blood), [accessibility.m](native/accessibility.m) | partial | Checks hit window and nearest scroll pane. Requires a direct window association. |
| [ProviderEndpoint.swift](../Sources/TandemCore/ProviderEndpoint.swift) | [planner.blood](src/planner.blood), [transport.m](native/transport.m) | partial | HTTPS or explicit loopback, no credentials in URL, no redirects. More restrictive address syntax. |
| [ScriptRunner.swift](../Sources/TandemCore/ScriptRunner.swift) | [desktop.blood](src/desktop.blood), [script.m](native/script.m) | partial | Separate helper, empty inherited environment, timeout and termination. No independent blocked-main-thread watchdog. |
| [SecretRedactor.swift](../Sources/TandemCore/SecretRedactor.swift) | [redaction.blood](src/redaction.blood), [tree.blood](src/tree.blood), [diff.blood](src/diff.blood), [script.blood](src/script.blood) | partial | Token families, private blocks, JWT, SSNs, card checks and split-field handling. Incomplete pattern and Unicode parity. |
| [SpeculativePlan.swift](../Sources/TandemCore/SpeculativePlan.swift) | — | not ported | Planner starts after submission. |
| [Speech.swift](../Sources/TandemCore/Speech.swift) | [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | On-device Apple speech into an editable draft. No server recognition or automatic submission. |
| [SpeechEndpoint.swift](../Sources/TandemCore/SpeechEndpoint.swift) | [speech.blood](src/speech.blood), [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | RMS, silence, pause cues and generation checks on initial dictation. Corrections use manual or recognizer completion. |
| [SpokenReplies.swift](../Sources/TandemCore/SpokenReplies.swift) | [replies.blood](src/replies.blood), [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | Optional sentence queue, pause/interrupt and code omission. Lightweight Markdown parsing. |
| [TargetChoice.swift](../Sources/TandemCore/TargetChoice.swift) | [targets.blood](src/targets.blood), [tree.blood](src/tree.blood) | partial | Exact labels, candidates and first through fifth ordinals. No interactive choice model. |
| [ToolHost.swift](../Sources/TandemCore/ToolHost.swift) | [host.blood](src/host.blood), [policy.blood](src/policy.blood), [desktop.blood](src/desktop.blood) | partial | Validation, capability filters, approval, revalidation and serialized execution. No asynchronous per-request cancellation. |
| [Tools.swift](../Sources/TandemCore/Tools.swift) | [catalog.blood](src/catalog.blood), [tools.blood](src/tools.blood), [policy.blood](src/policy.blood), [annotations.blood](src/annotations.blood) | partial | All 19 planner names and argument schemas. Adapted descriptions and stricter execution constraints. |
| [UIDiff.swift](../Sources/TandemCore/UIDiff.swift) | [diff.blood](src/diff.blood), [attempts.blood](src/attempts.blood) | partial | Duplicate-aware differences, state and focus changes and limited disclosure. No full AX completeness parity. |
| [UITree.swift](../Sources/TandemCore/UITree.swift) | [tree.blood](src/tree.blood), [desktop.blood](src/desktop.blood), [accessibility.m](native/accessibility.m) | partial | Bounded traversal, pruning, secure subtrees and element IDs. Fewer AX attributes and fallback reads. |
| [VisionBenchmark.swift](../Sources/TandemCore/VisionBenchmark.swift) | — | not ported | Benchmark subcommand returns an unsupported error. |
| [VoiceArrows.swift](../Sources/TandemCore/VoiceArrows.swift) | [speech.blood](src/speech.blood) | partial | Whole utterance validation only. No continuous arrow input mode. |
| [WorkspaceActions.swift](../Sources/TandemCore/WorkspaceActions.swift) | [desktop.blood](src/desktop.blood), [workspace.m](native/workspace.m) | partial | Running apps, app activation, standard folders, reveal verified temporary note, open Safari URL. Limited app discovery. |

### TandemMCP

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [ApprovalDialog.swift](../Sources/TandemMCP/ApprovalDialog.swift) | [policy.blood](src/policy.blood), [workspace.m](native/workspace.m), [overlay.m](native/overlay.m) | partial | Deny default, delayed click and focus restoration. No Swift concurrency fallback timer. |
| [Server.swift](../Sources/TandemMCP/Server.swift) | [mcp.blood](src/mcp.blood), [main.blood](src/main.blood), [bridge.m](native/bridge.m) | partial | Newline JSON-RPC, initialization, hints, list, call, errors, signals and EOF. Serial requests, no concurrent cancellation notifications. |

### TandemScript

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [main.swift](../Sources/TandemScript/main.swift) | [script.blood](src/script.blood), [script.m](native/script.m) | partial | AppleScript via stdin, bounded redacted output and generic failures. Separate executable name. |

## Test mapping

### TandemAppTests

| Swift file | Swift tests | Blood or native files | Status | Scope and gaps |
|---|---:|---|---|---|
| [CorrectionFlowTests.swift](../Tests/TandemAppTests/CorrectionFlowTests.swift) | 44 | [loop_tests.blood](tests/loop_tests.blood), [routing_tests.blood](tests/routing_tests.blood), [panel.m](tests/panel.m) | partial | Superseding a review, ordered revisions and follow-up drafts. No full asynchronous provider or speech matrix. |
| [HotKeyTests.swift](../Tests/TandemAppTests/HotKeyTests.swift) | 3 | [app_tests.blood](tests/app_tests.blood) | partial | Handler and registration failure notices only. No OS registration or rebinding test. |
| [LauncherTests.swift](../Tests/TandemAppTests/LauncherTests.swift) | 10 | [launcher_tests.blood](tests/launcher_tests.blood) | partial | Fuzzy match, exact names, math, conversions, rejection of compound launches. No UI or routines. |
| [LoopbackProvider.swift](../Tests/TandemAppTests/LoopbackProvider.swift) | 0 | [loopback.py](tests/loopback.py) | partial | Standalone loopback HTTP fixture for the CLI. No embedded app harness. |
| [PanelTests.swift](../Tests/TandemAppTests/PanelTests.swift) | 7 | [app_tests.blood](tests/app_tests.blood), [loop_tests.blood](tests/loop_tests.blood), [panel.m](tests/panel.m) | partial | Guide restrictions, evidence and hidden panel controls. No rendered UI or pointer takeover. |
| [PermissionTests.swift](../Tests/TandemAppTests/PermissionTests.swift) | 4 | — | not ported | Prompt-state model and setup window missing. The CLI status check covers a different interface. |
| [RevisionTests.swift](../Tests/TandemAppTests/RevisionTests.swift) | 1 | [panel.m](tests/panel.m) | partial | Real hidden panel restores the draft without resubmission. No provider in flight. |
| [SettingsFormTests.swift](../Tests/TandemAppTests/SettingsFormTests.swift) | 2 | [settings_tests.blood](tests/settings_tests.blood) | partial | Default local provider only. Preset draft, save and revert unavailable. |
| [SkydiveParityEvalTests.swift](../Tests/TandemAppTests/SkydiveParityEvalTests.swift) | 1 | — | not ported | Opt-in desktop evaluation remains Swift-only. |
| [VoiceTests.swift](../Tests/TandemAppTests/VoiceTests.swift) | 17 | [app_tests.blood](tests/app_tests.blood), [routing_tests.blood](tests/routing_tests.blood), [speech_tests.blood](tests/speech_tests.blood) | partial | Vocabulary, stale sessions and speech defaults. No audio device or end-to-end correction capture. |

### TandemCoreTests

| Swift file | Swift tests | Blood or native files | Status | Scope and gaps |
|---|---:|---|---|---|
| [AXLiveCacheTests.swift](../Tests/TandemCoreTests/AXLiveCacheTests.swift) | 9 | — | not ported | No AX observer cache. |
| [AnnotationTests.swift](../Tests/TandemCoreTests/AnnotationTests.swift) | 8 | [tools_tests.blood](tests/tools_tests.blood), [input_tests.blood](tests/input_tests.blood) | partial | Schemas, colors, geometry, batching and clear. No live overlay windows. |
| [ChangeCheckTests.swift](../Tests/TandemCoreTests/ChangeCheckTests.swift) | 77 | [observation_tests.blood](tests/observation_tests.blood), [targets_tests.blood](tests/targets_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Diff, counts, disclosure, focus, incomplete snapshots and repeat guards. Missing most native AX cases. |
| [ChatStreamTests.swift](../Tests/TandemCoreTests/ChatStreamTests.swift) | 6 | [planner_tests.blood](tests/planner_tests.blood) | ported | Six stream parser cases including malformed deltas, escaping and final validation. |
| [CoreTests.swift](../Tests/TandemCoreTests/CoreTests.swift) | 15 | [tools_tests.blood](tests/tools_tests.blood), [observation_tests.blood](tests/observation_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [redaction_tests.blood](tests/redaction_tests.blood), [routing_tests.blood](tests/routing_tests.blood), [app_tests.blood](tests/app_tests.blood) | partial | Schemas, pruning, policy, context, provider validation and clipping. No full executor matrix. |
| [CorrectionTests.swift](../Tests/TandemCoreTests/CorrectionTests.swift) | 21 | [routing_tests.blood](tests/routing_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Lifecycle, intent, request ordering and action evidence. Missing pointer and async races. |
| [DecisionRouterTests.swift](../Tests/TandemCoreTests/DecisionRouterTests.swift) | 9 | [decision_tests.blood](tests/decision_tests.blood), [routing_tests.blood](tests/routing_tests.blood) | partial | Redacted request, confidence, allowlists, local precedence, target drift and fallback with a fake decision service. No external call or spelling pipeline. |
| [DeferredSpellingTests.swift](../Tests/TandemCoreTests/DeferredSpellingTests.swift) | 1 | — | not ported | No deferred spelling pipeline. |
| [DictationPreloadTests.swift](../Tests/TandemCoreTests/DictationPreloadTests.swift) | 16 | — | not ported | No preloaded observation pipeline. |
| [FrameSelectionTests.swift](../Tests/TandemCoreTests/FrameSelectionTests.swift) | 4 | [observation_tests.blood](tests/observation_tests.blood) | ported | All four pure tile, freshness, threshold and sizing scenarios. |
| [IdaUXTests.swift](../Tests/TandemCoreTests/IdaUXTests.swift) | 21 | [targets_tests.blood](tests/targets_tests.blood), [observation_tests.blood](tests/observation_tests.blood) | partial | Candidates, label matching, ordinals and exclusions. Missing interactive choice and speech. |
| [LiveCaptureTests.swift](../Tests/TandemCoreTests/LiveCaptureTests.swift) | 14 | — | not ported | Still-image masking has a separate synthetic test. No live capture source. |
| [LiveLoopTests.swift](../Tests/TandemCoreTests/LiveLoopTests.swift) | 10 | — | not ported | No live session lifecycle. |
| [LiveRequestTests.swift](../Tests/TandemCoreTests/LiveRequestTests.swift) | 12 | [planner_tests.blood](tests/planner_tests.blood) | partial | Image expiry and history compaction. No live stream refresh. |
| [LiveSettingsTests.swift](../Tests/TandemCoreTests/LiveSettingsTests.swift) | 3 | [settings_tests.blood](tests/settings_tests.blood), [planner_tests.blood](tests/planner_tests.blood) | partial | Capability intersection and loopback guards. No live options decoding. |
| [LocalCommandRouterTests.swift](../Tests/TandemCoreTests/LocalCommandRouterTests.swift) | 21 | [routing_tests.blood](tests/routing_tests.blood), [targets_tests.blood](tests/targets_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Launch, press, shortcut, scroll, repeat, filters and denial. Missing interactive resolution. |
| [LoopTests.swift](../Tests/TandemCoreTests/LoopTests.swift) | 23 | [loop_tests.blood](tests/loop_tests.blood), [routing_tests.blood](tests/routing_tests.blood) | partial | Fake services exercise dispatch, denial, step/time limits, evidence, target drift and stop. No complete race matrix. |
| [NearbySpellingTests.swift](../Tests/TandemCoreTests/NearbySpellingTests.swift) | 3 | — | not ported | No local spelling model. |
| [RedactionTests.swift](../Tests/TandemCoreTests/RedactionTests.swift) | 34 | [redaction_tests.blood](tests/redaction_tests.blood), [observation_tests.blood](tests/observation_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [script_tests.blood](tests/script_tests.blood), [blackout.m](tests/blackout.m) | partial | Recognizer families, JSON, AX, truncation and synthetic JPEG masks. No full fixture or native snapshot matrix. |
| [SpeechEndpointTests.swift](../Tests/TandemCoreTests/SpeechEndpointTests.swift) | 11 | [routing_tests.blood](tests/routing_tests.blood), [speech_tests.blood](tests/speech_tests.blood), [app_tests.blood](tests/app_tests.blood) | partial | Frame timing, late cues, revisions, noise and withdrawn transcripts. No real PCM or spoken fixtures. |
| [SpokenRepliesTests.swift](../Tests/TandemCoreTests/SpokenRepliesTests.swift) | 3 | [speech_tests.blood](tests/speech_tests.blood) | ported | All three cases for labels and code, silence and legacy settings. No audible output asserted. |
| [StreamingPlannerTests.swift](../Tests/TandemCoreTests/StreamingPlannerTests.swift) | 24 | [planner_tests.blood](tests/planner_tests.blood), [loopback.py](tests/loopback.py) | partial | SSE framing, first-request fallback, parallel refusal, consent, redirects and HTTP errors. No full transport matrix. |
| [VisionBenchmarkTests.swift](../Tests/TandemCoreTests/VisionBenchmarkTests.swift) | 3 | — | not ported | No benchmark command implementation. |
| [VisualProbeTests.swift](../Tests/TandemCoreTests/VisualProbeTests.swift) | 1 | — | not ported | No model visual-probe harness. |

### TandemMCPTests

| Swift file | Swift tests | Blood or native files | Status | Scope and gaps |
|---|---:|---|---|---|
| [CLIToolListTests.swift](../Tests/TandemMCPTests/CLIToolListTests.swift) | 1 | [protocol_tests.blood](tests/protocol_tests.blood), [stdio.py](tests/stdio.py), [reference.py](tests/reference.py) | ported | All 19 signatures and order compared against the Swift executable. |
| [DesktopFeedbackTests.swift](../Tests/TandemMCPTests/DesktopFeedbackTests.swift) | 1 | — | not ported | No interactive marker or focus verification. |
| [ShutdownTests.swift](../Tests/TandemMCPTests/ShutdownTests.swift) | 5 | [signals.py](tests/signals.py) | partial | Process termination on EOF, SIGINT and SIGTERM during wait. No suspended script or modal-loop test. |
| [StdioTests.swift](../Tests/TandemMCPTests/StdioTests.swift) | 6 | [protocol_tests.blood](tests/protocol_tests.blood), [stdio.py](tests/stdio.py), [reference.py](tests/reference.py) | partial | Real subprocess sessions and in-memory JSON-RPC. No MCP SDK client, live windows or full malformed request matrix. |
| [ToolCallTests.swift](../Tests/TandemMCPTests/ToolCallTests.swift) | 13 | [protocol_tests.blood](tests/protocol_tests.blood), [loop_tests.blood](tests/loop_tests.blood), [tools_tests.blood](tests/tools_tests.blood) | partial | Validation, disclosure, capability filtering, denial, reentrancy and missing images. No complete native round trip. |

## Other Swift files

| Swift file | Blood file | Status | Scope and gaps |
|---|---|---|---|
| [Package.swift](../Package.swift) | [package.blood](package.blood) | partial | One Blood package, separate executable entry points and shared namespaces. |
| [docs/evidence/parity-round-3/Round3Evidence.swift](../docs/evidence/parity-round-3/Round3Evidence.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-ida-ux/harness/PanelEvidence.swift](../docs/evidence/pr-ida-ux/harness/PanelEvidence.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-secret-redaction/harness/PayloadEvidence.swift](../docs/evidence/pr-secret-redaction/harness/PayloadEvidence.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-secret-redaction/harness/ScreenshotEvidence.swift](../docs/evidence/pr-secret-redaction/harness/ScreenshotEvidence.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-what-changed/harness/PanelEvidence.swift](../docs/evidence/pr-what-changed/harness/PanelEvidence.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-what-changed/harness/Responder.swift](../docs/evidence/pr-what-changed/harness/Responder.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [docs/evidence/pr-what-changed/harness/main/Responder.swift](../docs/evidence/pr-what-changed/harness/main/Responder.swift) | — | not ported | Reference-only UI or payload evidence harness. |
| [scripts/speech/Trial.swift](../scripts/speech/Trial.swift) | — | not ported | Optional Swift speech or spelling benchmark. |
| [scripts/spelling/Benchmark.swift](../scripts/spelling/Benchmark.swift) | — | not ported | Optional Swift speech or spelling benchmark. |
