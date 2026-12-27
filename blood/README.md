# Tandem in Blood

This is an experimental, partial port of [Tandem](../README.md) for Apple Silicon and macOS 15+. The checked-out Swift reference is `914c8f9c4e6c890839d5c58e72975cb76c607abe`. The Blood planner also implements the DeepSeek change from `0f8a9092` without incorporating main into this branch. The Blood app, CLI, MCP server and script helper can be built and run independently of Swift. The app is a local development bundle with its own identifier. There is no installer, distribution signing or release integration here.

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
blood lint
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

The default provider is `http://127.0.0.1:18642/v1` with `Qwen3-1.7B-Q4_K_M`. No model server is bundled. The CLI accepts `--base-url`, `--model`, `--key-env NAME`, `--no-stream`, `--instructions`, `--timeout` and `--max-steps`. Provide a variable **name** only. In the app use **Key…** for a separate Keychain entry scoped to the endpoint. **Guide** restricts tools to observation, waiting and visual guidance. **Vision** and **Speak reply** default off. Provider and voice settings last for the session. Routines and the clipboard opt-in persist in the preview app’s preferences.

The optional CLI flag `--decision-key-env NAME` allows Gemini Decision 2 to classify a redacted goal after local routing misses. It makes a separate request to Google even when the chat provider is local. It sends no history, screen payload or custom instructions. Without this flag that route is disabled. A qualifying response only selects a phrase to resolve locally. The normal allowlist and review policy still apply.

### Live vision and benchmarking

```sh
../.build/tandem-blood --live-vision --live-fps 2 --live-max-edge 768 --live-threshold 8 --live-quality 0.75 "Inspect this window and describe what changes."
../.build/tandem-blood vision-bench --max-edges 448,768,1280 --frames 5
```

Use an interactive terminal. Bring the intended window forward during the three-second countdown. Live mode requires a loopback chat provider, `get_ui_tree` and `screenshot`. It restricts the planner to observation, waiting and visual guidance. The first approved inspection pins a single main-display window. ScreenCaptureKit continuously samples a 64 × 64 luma grid. At planner turns a changed tile triggers a fresh, masked capture. An explicit screenshot requests a refresh even when the window is idle. Each image needs its own approval. The planner drops image bytes after that turn. A focus change, capture error or denied image stops the run.

Valid ranges are 1–10 fps, a 64–4096 pixel maximum edge, a 1–255 change threshold and JPEG quality 0–1. The benchmark uses `http://127.0.0.1:18652/v1` and `local-vlm` by default. Override with `--base-url` and `--model`. It asks to inspect locally, then takes 1–100 individually reviewed samples per edge. JSON rows contain measurements and medians. Responses and JPEGs stay out of the report.

Direct `api.deepseek.com` requests disable thinking. On `openrouter.ai` only models starting with `deepseek/` disable reasoning. An HTTP 400 mentioning either option as a word removes the switch for the run and retries once. The separate streaming fallback remains available. Other endpoints get neither field.

### In the panel

- **Permissions…** checks Accessibility, Screen Recording, Microphone and Speech Recognition. Choose a row to request eligible access or open its System Settings pane. Refresh to check again. An ambiguous press offers a numbered list. Select, type or say a number. Review the press separately.
- **Preload** defaults off. Enabling it allows local AX warmup, nearby spelling suggestions and pointer hits while dictating. A stable draft may reach a **keyless loopback model before Run**. The app checks for an absent Keychain entry without requesting a secret. Only a matching submitted first request can consume the speculative response. Actions still require Run and normal review. Spelling and pointer hints require separate review and a current target. Remote providers do not receive these hints.
- **Voice Arrows** sends final on-device phrases such as “left then up” to the focused control. Use up to eight directions at a time. Say “stop” or press Stop to end the session. It requires Accessibility and voice permissions, refuses secure focus, and is unavailable in Guide mode.
- **Clips…** opts into in-memory history of up to 20 distinct text clips. Monitoring starts with the next change. Disable or clear history to discard entries. Private text can evade filtering. Use “paste the previous clip” or “paste clip number three” and review the full replacement. Only AX selected-text replacement is attempted. Clip contents stay out of model prompts and conversation history.
- **Launcher…** creates, edits, reorders or deletes saved routines of 1–12 installed apps or folders. Use a unique name of up to 48 ASCII letters, digits or spaces. Say “start coding” or “run routine coding” for a routine named Coding. Review the ordered destinations together. An interrupted or failed step can leave earlier destinations open.

## Entry points and native boundary

[package.blood](package.blood) links the Objective-C files with ARC and the system frameworks. The package has no third-party Blood dependencies. Its namespaces share source and use separate entry points.

| Module | Files | Responsibility |
|---|---|---|
| Core | [contracts](src/contracts.blood), [catalog](src/catalog.blood), [tools](src/tools.blood), [annotations](src/annotations.blood), [policy](src/policy.blood), [redaction](src/redaction.blood) | Contracts, schemas, validation, masking and review policy |
| Planning and execution | [agent](src/agent.blood), [host](src/host.blood), [planner](src/planner.blood), [stream](src/stream.blood), [attempts](src/attempts.blood), [corrections](src/corrections.blood) | Step loop, action evidence, approval, supersession, retry guards, Chat Completions and SSE |
| Local interpretation | [routing](src/routing.blood), [routes](src/routes.blood), [decision](src/decision.blood), [targets](src/targets.blood), [launcher](src/launcher.blood) | Common actions and aliases, optional classification, control matching, app selection and arithmetic |
| Observation and voice | [tree](src/tree.blood), [diff](src/diff.blood), [frames](src/frames.blood), [speech](src/speech.blood), [replies](src/replies.blood) | Pruning, change summaries, frame selection, speech endpoint and spoken text |
| Dictation | [preload](src/preload.blood), [spelling](src/spelling.blood), [speculation](src/speculation.blood), [voice](src/voice.blood) | Current-window context, local vocabulary, early planning and final command input |
| App utilities | [permissions](src/permissions.blood), [clips](src/clips.blood), [routines](src/routines.blood) | Permission requests, clipboard and launcher policy |
| Measurement | [benchmark](src/benchmark.blood) | Reviewed local model samples and numerical summaries |
| Desktop | [native](src/native.blood), [desktop](src/desktop.blood), [keys](src/keys.blood), [overlay](src/overlay.blood) | Bridge declarations, HTTP transport policy, native dispatch and mark positioning |
| CLI and MCP | [main](src/main.blood), [cli](src/cli.blood), [mcp](src/mcp.blood) | `tandem.main` dispatches CLI goals or the MCP stdio server with cooperative cancellation |
| App | [app](src/app.blood) | `tandem.app.main` provides the panel front end and coordinates the model, voice, capabilities and Keychain |
| Script | [script](src/script.blood) | `tandem.script.main` reads AppleScript from stdin and returns bounded, redacted output |

The Blood services `Planner`, `Desktop` and `Front` isolate the agent loop from UI and transport. `Bridge` and `Panel` are extern services. Calls use fixed-width scalars or byte slices, with length-checked replies copied from a single-consumer native buffer. The app runs serially on the main thread and pumps events during waits. The native layer owns macOS objects, AppKit rendering, OS callbacks, process management, AX reference identity and event posting.

| Native implementation | Connected APIs |
|---|---|
| [bridge.h](native/bridge.h), [bridge.m](native/bridge.m) | Reply buffer, signals, run loop, permissions and [bounded request queue](native/requests.inc) |
| [transport.m](native/transport.m) | Ephemeral NSURLSession, HTTP status and bytes, SSE lines, redirect refusal |
| [workspace.m](native/workspace.m) | NSWorkspace, app discovery, folder and temporary note actions, TTY and AppKit approval |
| [accessibility.m](native/accessibility.m) | AX tree and retained references, hit checks, AXPress and AXValue, CGEvent text, keys, clicks and wheel events |
| [capture.m](native/capture.m), [overlay.m](native/overlay.m) | ScreenCaptureKit streams and still capture, AX masks, JPEG conversion, nonactivating highlights and teaching marks |
| [routines.m](native/routines.m) | File picker, preferences, destination checks and workspace launches |
| [app.m](native/app.m) | NSPanel, HUD, menu-bar button, Carbon shortcut, Escape monitors, draft, corrections and action trail |
| [speech.m](native/speech.m), [keychain.m](native/keychain.m) | On-device SFSpeechRecognizer, AVAudioEngine levels, AVSpeechSynthesizer and Security.framework |
| [script.m](native/script.m) | NSTask with a separate helper and empty environment, NSAppleScript in the helper |

## Safety and limitations

- The agent checks permissions, current target, deadline, corrections and approval before dispatch. External MCP changes and sensitive reads require review. Tool annotations are metadata only. CLI approval requires interactive stdin and stderr. AppKit review defaults to Deny and requires a delayed mouse click. This check filters events from this process and cannot authenticate a person against every other automation tool.
- IDs refer to the most recent inspected window. A desktop action invalidates the inspection. Clicks require a current matching AX hit and retained geometry on the main display. Scrolling uses the existing pointer over the verified window or pane. A posted event alone does not prove a UI change.
- **Treat screenshots as sensitive.** Still capture requires Vision, inspection, review, Screen Recording and a unique matching window entirely on the main display. It masks AX-exposed text regions before and after capture. Text inside images, canvases and content missing from AX may remain visible. There is no OCR guarantee. Text redaction is pattern-based and can miss unfamiliar or fragmented secrets. Keep Vision off for sensitive work.
- AppleScript is powerful and runs with your privileges. Inspect the entire script before allowing it. The separate helper provides process isolation and runs without a sandbox. Missing helpers, inaccessible windows, refused permissions and uncertain captures return failures. Stop cannot undo completed actions. A blocked native call may delay cancellation.
- Local AX label lookup caches one observed front window for up to 1.5 seconds. Focus, window, layout, title, activation and text notifications invalidate it. Missing observers or incomplete snapshots force fresh reads. Target validation and action evidence read through.
- MCP tools retain exclusive access to the desktop. During a tool, run-loop checkpoints drain stdin and recognize `notifications/cancelled` for active and queued calls. A matching string or integer ID receives error `-32800`. Unrelated frames stay ordered. Limits are 1 MiB per line and 256 queued frames or 8 MiB. Cancellation cannot interrupt a blocked system call or undo input. There is no forced-exit watchdog.
- Live capture is for a single local window. Local models can store inputs. Disable optional decision routing when all traffic must stay local. The benchmark and live run use the same masking limits as still capture.

## Verification

Run [verify.sh](verify.sh) from this directory with the SDK on PATH and Python 3 available. It runs the Blood checks and builds, native release tests, app smoke, loopback HTTP, real stdio, shutdown checks, synthetic JPEG masking, AppleScript arithmetic, permission field validation and a hidden AppKit panel harness. If the Swift debug CLI is present, [reference.py](tests/reference.py) also compares tool metadata between the two executables. See [VERIFICATION.md](VERIFICATION.md) for the commands, output, skipped Swift cases and remaining desktop checks.

The Swift baseline has **464 tests** across three targets, with **448 passed, 16 skipped and zero failures**. The Blood suite has **165 passing tests**. Python and Objective-C integration checks are separate. Several Blood tests group multiple Swift inputs, and some are new regressions. Those totals cannot be converted into a one-to-one coverage percentage.

The tables below cover every file under `Sources` and `Tests`. **Ported** means the listed behavior or all test scenarios for that file were translated. **Partial** means the named subset works or has targeted tests. **Not ported** identifies a gap. A test mapping with a native or Python path identifies a separate integration check. A mapping never establishes live desktop parity. Swift counts are test declarations, excluding parameter repetitions. The loopback helper declares zero tests.

Of 58 Swift source files, 4 are marked ported and 54 partial. Of 39 test and fixture files, 6 are marked ported and 33 partial. All 11 previously unmapped files in each group now have implementations or targeted probes. The separate historical evidence scripts below remain outside these counts.

## Source mapping

### TandemApp

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [AppModel.swift](../Sources/TandemApp/AppModel.swift) | [app.blood](src/app.blood), [preload.blood](src/preload.blood), [speculation.blood](src/speculation.blood), [app.m](native/app.m) | partial | Session, revisions, voice and opt-in preload. Explicit submission and fewer asynchronous transitions. |
| [Callout.swift](../Sources/TandemApp/Callout.swift) | [overlay.blood](src/overlay.blood), [overlay.m](native/overlay.m) | partial | Noninteractive highlight. Different drawing and fade behavior. |
| [ClipHistory.swift](../Sources/TandemApp/ClipHistory.swift) | [clips.blood](src/clips.blood), [app.m](native/app.m) | partial | Opt-in polling, excluded types, redaction, size and history limits, clearing and numbered commands. Polling pauses while the app is busy. |
| [HotKey.swift](../Sources/TandemApp/HotKey.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Fixed Carbon binding, Escape monitors and error notices. No shortcut recorder or rebinding. |
| [Launcher.swift](../Sources/TandemApp/Launcher.swift) | [launcher.blood](src/launcher.blood), [routines.blood](src/routines.blood), [clips.blood](src/clips.blood), [workspace.m](native/workspace.m) | partial | App ranking, named routines and clips. No learned usage ranking or favorites. |
| [LauncherExecution.swift](../Sources/TandemApp/LauncherExecution.swift) | [app.blood](src/app.blood), [routines.blood](src/routines.blood), [routines.m](native/routines.m), [workspace.m](native/workspace.m) | partial | Reviewed ordered routines, folders and apps. Folder launches report acceptance only. |
| [LauncherSettings.swift](../Sources/TandemApp/LauncherSettings.swift) | [routines.blood](src/routines.blood), [routines.m](native/routines.m), [clips.blood](src/clips.blood) | partial | Saved app and folder routines with native picker, editing and removal. Clips have a separate control. No extra app catalog or ranking reset. |
| [LauncherView.swift](../Sources/TandemApp/LauncherView.swift) | [app.blood](src/app.blood), [workspace.m](native/workspace.m) | partial | Modal app chooser. No live search list. |
| [Panel.swift](../Sources/TandemApp/Panel.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Nonactivating panel, HUD, trail, corrections and Stop. Different layout and focus behavior. |
| [PermissionsView.swift](../Sources/TandemApp/PermissionsView.swift) | [permissions.blood](src/permissions.blood), [bridge.m](native/bridge.m), [app.m](native/app.m) | partial | Four access checks, per-session attempts, prompts, settings links and refresh. Modal checklist with manual refresh. |
| [QuickMath.swift](../Sources/TandemApp/QuickMath.swift) | [launcher.blood](src/launcher.blood) | partial | Two operands and selected distance, mass and temperature units only. |
| [SettingsView.swift](../Sources/TandemApp/SettingsView.swift) | [app.blood](src/app.blood), [app.m](native/app.m), [keychain.m](native/keychain.m) | partial | Per-session provider, model, key, Guide, Vision and speech. No full saved preferences UI. |
| [TandemApp.swift](../Sources/TandemApp/TandemApp.swift) | [app.blood](src/app.blood), [app.m](native/app.m) | partial | Accessory app with menu-bar control. Closing the request window exits. |
| [TargetPrompt.swift](../Sources/TandemApp/TargetPrompt.swift) | [targets.blood](src/targets.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood), [voice.blood](src/voice.blood), [app.m](native/app.m) | partial | Choose a numbered control by menu, typing or on-device speech. Three attempts and separate press approval. App only. |

### TandemCLI

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [CLI.swift](../Sources/TandemCLI/CLI.swift) | [main.blood](src/main.blood), [cli.blood](src/cli.blood), [benchmark.blood](src/benchmark.blood) | partial | Goal runner, live options, benchmark, JSON events, permissions, tool listing and MCP. Total timing only for normal goals. |

### TandemCore

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [AXLiveCache.swift](../Sources/TandemCore/AXLiveCache.swift) | [desktop.blood](src/desktop.blood), [accessibility.m](native/accessibility.m) | partial | Lazy AX observer, TTL, generation and activation invalidation. One window, synchronous traversal and immediate invalidation instead of a multi-app LRU and debounce. |
| [ActionReview.swift](../Sources/TandemCore/ActionReview.swift) | [policy.blood](src/policy.blood), [host.blood](src/host.blood), [workspace.m](native/workspace.m) | partial | Visible controls, target and arguments, disclosure and decline. Different dialog copy and mouse confirmation. |
| [AgentLoop.swift](../Sources/TandemCore/AgentLoop.swift) | [agent.blood](src/agent.blood), [host.blood](src/host.blood), [frames.blood](src/frames.blood), [attempts.blood](src/attempts.blood), [corrections.blood](src/corrections.blood) | partial | Step loop, review, correction handling, capture lifecycle and desktop evidence. Live capture failures stop at checkpoints. |
| [AnnotationOverlay.swift](../Sources/TandemCore/AnnotationOverlay.swift) | [overlay.blood](src/overlay.blood), [overlay.m](native/overlay.m) | partial | Native marks and transient highlight. No full Swift rendering or display parity check. |
| [AnnotationTools.swift](../Sources/TandemCore/AnnotationTools.swift) | [annotations.blood](src/annotations.blood), [tools.blood](src/tools.blood), [catalog.blood](src/catalog.blood) | ported | Mark schema, validation, limits and replacement semantics. |
| [Annotations.swift](../Sources/TandemCore/Annotations.swift) | [annotations.blood](src/annotations.blood), [overlay.blood](src/overlay.blood) | partial | Coordinate and ID-based circles, arrows, labels and colors. Layout and text metrics differ. |
| [ChatPlanner.swift](../Sources/TandemCore/ChatPlanner.swift) | [planner.blood](src/planner.blood), [stream.blood](src/stream.blood), [native.blood](src/native.blood), [app.blood](src/app.blood), [transport.m](native/transport.m) | partial | Chat Completions, SSE fallback, compaction, reviewed live images, speculative reuse and DeepSeek controls. Different prompt and fallback matching. |
| [ChatStream.swift](../Sources/TandemCore/ChatStream.swift) | [stream.blood](src/stream.blood) | partial | Strict single call and final-frame parsing. Rejects multiple calls and incomplete streams. |
| [ClipTarget.swift](../Sources/TandemCore/ClipTarget.swift) | [clips.blood](src/clips.blood), [accessibility.m](native/accessibility.m) | ported | Reviewed selected-text replacement checks identity, role, secure state, write access and current app. No keystrokes or pasteboard writes. |
| [Contracts.swift](../Sources/TandemCore/Contracts.swift) | [contracts.blood](src/contracts.blood), [host.blood](src/host.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood) | partial | Service contracts, live bounds and read-only filters. No complete persisted settings migration. |
| [Conversation.swift](../Sources/TandemCore/Conversation.swift) | [corrections.blood](src/corrections.blood), [app.blood](src/app.blood) | partial | Bounded recent whole turns. In-memory context is reset on provider or capability changes. |
| [Corrections.swift](../Sources/TandemCore/Corrections.swift) | [corrections.blood](src/corrections.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood) | partial | Queued and in-flight revisions, folding, Stop discard and draft recovery. No individual discard button. |
| [DecisionRouter.swift](../Sources/TandemCore/DecisionRouter.swift) | [decision.blood](src/decision.blood), [routing.blood](src/routing.blood), [native.blood](src/native.blood), [transport.m](native/transport.m) | partial | Opt-in Gemini routing from the CLI, fixed vocabulary and local resolution. No automatic environment lookup or app toggle. |
| [DictationPreload.swift](../Sources/TandemCore/DictationPreload.swift) | [preload.blood](src/preload.blood), [app.blood](src/app.blood), [accessibility.m](native/accessibility.m), [speech.m](native/speech.m) | partial | Session-bound AX warmup, nearby hints and revalidated phrase-time hits. No 50 ms cursor trajectory or automatic submission. |
| [FrameSelection.swift](../Sources/TandemCore/FrameSelection.swift) | [frames.blood](src/frames.blood), [desktop.blood](src/desktop.blood) | ported | Even dimensions, tiled luma threshold, refresh and freshness wired to the stream. |
| [Input.swift](../Sources/TandemCore/Input.swift) | [desktop.blood](src/desktop.blood), [keys.blood](src/keys.blood), [accessibility.m](native/accessibility.m) | partial | US key map, targeted keyboard, Unicode text, click and wheel dispatch. No automatic pointer movement. |
| [Keychain.swift](../Sources/TandemCore/Keychain.swift) | [app.blood](src/app.blood), [keychain.m](native/keychain.m) | partial | Read, save and delete per endpoint using an isolated service. No existing account migration. |
| [LiveFrame.swift](../Sources/TandemCore/LiveFrame.swift) | [frames.blood](src/frames.blood), [desktop.blood](src/desktop.blood), [capture.m](native/capture.m) | partial | Complete frame sampling, stale timestamp rejection and masked JPEG measurements. Keeps only the latest luma sample. |
| [LiveObservation.swift](../Sources/TandemCore/LiveObservation.swift) | [agent.blood](src/agent.blood), [frames.blood](src/frames.blood), [desktop.blood](src/desktop.blood), [capture.m](native/capture.m) | partial | Pinned stream, per-image approval, validation and teardown. Requires an exact unique main-display window. Idle refresh takes a fresh still without restarting the stream. |
| [LocalCommandRouter.swift](../Sources/TandemCore/LocalCommandRouter.swift) | [routing.blood](src/routing.blood), [routes.blood](src/routes.blood), [targets.blood](src/targets.blood), [agent.blood](src/agent.blood) | partial | Common actions, repeat, shortcuts and press disambiguation. Smaller phrase set. |
| [LocalLaunchRouter.swift](../Sources/TandemCore/LocalLaunchRouter.swift) | [routing.blood](src/routing.blood), [routes.blood](src/routes.blood), [launcher.blood](src/launcher.blood) | partial | Common aliases, installed apps and standard folders. Catalog choices are app-only. |
| [MacExecutor.swift](../Sources/TandemCore/MacExecutor.swift) | [desktop.blood](src/desktop.blood), [attempts.blood](src/attempts.blood), [native.blood](src/native.blood), [accessibility.m](native/accessibility.m), [workspace.m](native/workspace.m), [capture.m](native/capture.m) | partial | Observed local lookup, fresh inspection, target checks and evidence. Bounded synchronous AX traversal. |
| [NearbySpelling.swift](../Sources/TandemCore/NearbySpelling.swift) | [spelling.blood](src/spelling.blood), [speech.m](native/speech.m) | partial | Bounded masked vocabulary, dictionary exclusions, compound and fuzzy matching, digit and domain guards. ASCII tokenization and a narrower dictation path. |
| [Permissions.swift](../Sources/TandemCore/Permissions.swift) | [cli.blood](src/cli.blood), [bridge.m](native/bridge.m) | ported | CLI emits all six permission status fields. App permission requests are tracked separately. |
| [PointerTargets.swift](../Sources/TandemCore/PointerTargets.swift) | [desktop.blood](src/desktop.blood), [accessibility.m](native/accessibility.m) | partial | Checks hit window and nearest scroll pane. Requires a direct window association. |
| [ProviderEndpoint.swift](../Sources/TandemCore/ProviderEndpoint.swift) | [planner.blood](src/planner.blood), [transport.m](native/transport.m) | partial | HTTPS or explicit loopback, no credentials in URL, no redirects. More restrictive address syntax. |
| [ScriptRunner.swift](../Sources/TandemCore/ScriptRunner.swift) | [desktop.blood](src/desktop.blood), [script.m](native/script.m) | partial | Separate helper, empty inherited environment, timeout and termination. No independent blocked-main-thread watchdog. |
| [SecretRedactor.swift](../Sources/TandemCore/SecretRedactor.swift) | [redaction.blood](src/redaction.blood), [tree.blood](src/tree.blood), [diff.blood](src/diff.blood), [script.blood](src/script.blood) | partial | Token families, private blocks, JWT, SSNs, card checks and split-field handling. Incomplete pattern and Unicode parity. |
| [SpeculativePlan.swift](../Sources/TandemCore/SpeculativePlan.swift) | [speculation.blood](src/speculation.blood), [planner.blood](src/planner.blood), [app.blood](src/app.blood), [transport.m](native/transport.m), [keychain.m](native/keychain.m) | partial | Opt-in, cancellable keyless loopback request after 250 ms of stable text. Match settings and normalized payload on submission. Bounded reuse wait and no Swift latency events. |
| [Speech.swift](../Sources/TandemCore/Speech.swift) | [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | On-device Apple speech into an editable draft. No server recognition or automatic submission. |
| [SpeechEndpoint.swift](../Sources/TandemCore/SpeechEndpoint.swift) | [speech.blood](src/speech.blood), [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | RMS, silence, pause cues and generation checks on initial dictation. Corrections use manual or recognizer completion. |
| [SpokenReplies.swift](../Sources/TandemCore/SpokenReplies.swift) | [replies.blood](src/replies.blood), [app.blood](src/app.blood), [speech.m](native/speech.m) | partial | Optional sentence queue, pause/interrupt and code omission. Lightweight Markdown parsing. |
| [TargetChoice.swift](../Sources/TandemCore/TargetChoice.swift) | [targets.blood](src/targets.blood), [agent.blood](src/agent.blood), [app.blood](src/app.blood) | partial | Exact labels, candidate lists, ordinals and spoken or typed numbers. Fewer contextual hints. |
| [ToolHost.swift](../Sources/TandemCore/ToolHost.swift) | [host.blood](src/host.blood), [mcp.blood](src/mcp.blood), [requests.inc](native/requests.inc) | partial | Validation, tool filters, revalidation, serial execution and cooperative cancellation at checkpoints. |
| [Tools.swift](../Sources/TandemCore/Tools.swift) | [catalog.blood](src/catalog.blood), [tools.blood](src/tools.blood), [policy.blood](src/policy.blood), [annotations.blood](src/annotations.blood) | partial | All 19 planner names and argument schemas. Adapted descriptions and stricter execution constraints. |
| [UIDiff.swift](../Sources/TandemCore/UIDiff.swift) | [diff.blood](src/diff.blood), [attempts.blood](src/attempts.blood) | partial | Duplicate-aware differences, state and focus changes and limited disclosure. No full AX completeness parity. |
| [UITree.swift](../Sources/TandemCore/UITree.swift) | [tree.blood](src/tree.blood), [desktop.blood](src/desktop.blood), [accessibility.m](native/accessibility.m) | partial | Bounded traversal, pruning, secure subtrees and element IDs. Fewer AX attributes and fallback reads. |
| [VisionBenchmark.swift](../Sources/TandemCore/VisionBenchmark.swift) | [benchmark.blood](src/benchmark.blood), [cli.blood](src/cli.blood), [capture.m](native/capture.m) | partial | Local reviewed samples, fixed prompt, timing and token medians. Generic stop reason and different stream teardown timing. |
| [VoiceArrows.swift](../Sources/TandemCore/VoiceArrows.swift) | [speech.blood](src/speech.blood), [voice.blood](src/voice.blood), [speech.m](native/speech.m), [accessibility.m](native/accessibility.m) | partial | Continuous on-device final phrases, cancellation, 80 ms spacing and focus checks. Requires a focused nonsecure control and limits each listen to 30 seconds. |
| [WorkspaceActions.swift](../Sources/TandemCore/WorkspaceActions.swift) | [desktop.blood](src/desktop.blood), [workspace.m](native/workspace.m) | partial | Running apps, app activation, standard folders, reveal verified temporary note, open Safari URL. Limited app discovery. |

### TandemMCP

| Swift file | Blood or native files | Status | Scope and gaps |
|---|---|---|---|
| [ApprovalDialog.swift](../Sources/TandemMCP/ApprovalDialog.swift) | [policy.blood](src/policy.blood), [workspace.m](native/workspace.m), [overlay.m](native/overlay.m) | partial | Deny default, delayed click and focus restoration. No Swift concurrency fallback timer. |
| [Server.swift](../Sources/TandemMCP/Server.swift) | [mcp.blood](src/mcp.blood), [main.blood](src/main.blood), [bridge.m](native/bridge.m), [requests.inc](native/requests.inc) | partial | Initialization, list, call, typed cancellation, signals and EOF. Desktop dispatch stays serialized. No SDK handler pool or watchdog. |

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
| [LauncherTests.swift](../Tests/TandemAppTests/LauncherTests.swift) | 10 | [launcher_tests.blood](tests/launcher_tests.blood) | partial | Math, ranking, launch restrictions, routine validation and clipboard history. No visible editor or actual launches. |
| [LoopbackProvider.swift](../Tests/TandemAppTests/LoopbackProvider.swift) | 0 | [loopback.py](tests/loopback.py) | partial | Standalone loopback HTTP fixture for the CLI. No embedded app harness. |
| [PanelTests.swift](../Tests/TandemAppTests/PanelTests.swift) | 7 | [app_tests.blood](tests/app_tests.blood), [loop_tests.blood](tests/loop_tests.blood), [panel.m](tests/panel.m) | partial | Guide restrictions, evidence and hidden panel controls. No rendered UI or pointer takeover. |
| [PermissionTests.swift](../Tests/TandemAppTests/PermissionTests.swift) | 4 | [app_tests.blood](tests/app_tests.blood) | partial | Preflight, attempt tracking, independent grants and restricted states. No system dialogs or rendered evidence. |
| [RevisionTests.swift](../Tests/TandemAppTests/RevisionTests.swift) | 1 | [panel.m](tests/panel.m) | partial | Real hidden panel restores the draft without resubmission. No provider in flight. |
| [SettingsFormTests.swift](../Tests/TandemAppTests/SettingsFormTests.swift) | 2 | [settings_tests.blood](tests/settings_tests.blood) | partial | Default local provider only. Preset draft, save and revert unavailable. |
| [SkydiveParityEvalTests.swift](../Tests/TandemAppTests/SkydiveParityEvalTests.swift) | 1 | [parity_tests.blood](tests/parity_tests.blood), [prefetch.py](tests/prefetch.py), [probes.m](tests/probes.m) | partial | Deterministic changed frames, steering, stop, target recovery and speculative transport. No full live desktop task or latency matrix. |
| [VoiceTests.swift](../Tests/TandemAppTests/VoiceTests.swift) | 17 | [app_tests.blood](tests/app_tests.blood), [routing_tests.blood](tests/routing_tests.blood), [speech_tests.blood](tests/speech_tests.blood) | partial | Arrow key sequences, cancellation, stale sessions and reply settings. No device audio or actual keyboard input. |

### TandemCoreTests

| Swift file | Swift tests | Blood or native files | Status | Scope and gaps |
|---|---:|---|---|---|
| [AXLiveCacheTests.swift](../Tests/TandemCoreTests/AXLiveCacheTests.swift) | 9 | [observation_tests.blood](tests/observation_tests.blood), [app_tests.blood](tests/app_tests.blood) | partial | TTL, absent observer and invalidation generation guards. No real AX callbacks, multi-app eviction or debounce. |
| [AnnotationTests.swift](../Tests/TandemCoreTests/AnnotationTests.swift) | 8 | [tools_tests.blood](tests/tools_tests.blood), [input_tests.blood](tests/input_tests.blood) | partial | Schemas, colors, geometry, batching and clear. No live overlay windows. |
| [ChangeCheckTests.swift](../Tests/TandemCoreTests/ChangeCheckTests.swift) | 77 | [observation_tests.blood](tests/observation_tests.blood), [targets_tests.blood](tests/targets_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Diff, counts, disclosure, focus, incomplete snapshots and repeat guards. Missing most native AX cases. |
| [ChatStreamTests.swift](../Tests/TandemCoreTests/ChatStreamTests.swift) | 6 | [planner_tests.blood](tests/planner_tests.blood) | ported | Six stream parser cases including malformed deltas, escaping and final validation. |
| [CoreTests.swift](../Tests/TandemCoreTests/CoreTests.swift) | 15 | [tools_tests.blood](tests/tools_tests.blood), [observation_tests.blood](tests/observation_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [redaction_tests.blood](tests/redaction_tests.blood), [routing_tests.blood](tests/routing_tests.blood), [app_tests.blood](tests/app_tests.blood) | partial | Schemas, pruning, policy, context, provider validation and clipping. No full executor matrix. |
| [CorrectionTests.swift](../Tests/TandemCoreTests/CorrectionTests.swift) | 21 | [routing_tests.blood](tests/routing_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Lifecycle, intent, request ordering and action evidence. Missing pointer and async races. |
| [DecisionRouterTests.swift](../Tests/TandemCoreTests/DecisionRouterTests.swift) | 9 | [decision_tests.blood](tests/decision_tests.blood), [routing_tests.blood](tests/routing_tests.blood) | partial | Redacted request, confidence, allowlists, local precedence, target drift and fallback with a fake decision service. No external call or spelling pipeline. |
| [DeferredSpellingTests.swift](../Tests/TandemCoreTests/DeferredSpellingTests.swift) | 1 | [spelling_tests.blood](tests/spelling_tests.blood) | partial | Ambiguous names and ordinary words with a supplied dictionary subset. Native system dictionary not exercised. |
| [DictationPreloadTests.swift](../Tests/TandemCoreTests/DictationPreloadTests.swift) | 16 | [app_tests.blood](tests/app_tests.blood), [spelling_tests.blood](tests/spelling_tests.blood) | partial | Session and generation validity, secure context exclusion, pointing phrases and plan equivalence. No cursor trajectory or live AX hits. |
| [FrameSelectionTests.swift](../Tests/TandemCoreTests/FrameSelectionTests.swift) | 4 | [observation_tests.blood](tests/observation_tests.blood) | ported | All four pure tile, freshness, threshold and sizing scenarios. |
| [IdaUXTests.swift](../Tests/TandemCoreTests/IdaUXTests.swift) | 21 | [targets_tests.blood](tests/targets_tests.blood), [observation_tests.blood](tests/observation_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Candidates, labels, ordinals, exclusions, number selection and cancellation. No speech hardware. |
| [LiveCaptureTests.swift](../Tests/TandemCoreTests/LiveCaptureTests.swift) | 14 | [blackout.m](tests/blackout.m), [loop_tests.blood](tests/loop_tests.blood) | partial | Real sample handler with generated pixel buffers, masks, denial and idle behavior. No actual shareable-window selection. |
| [LiveLoopTests.swift](../Tests/TandemCoreTests/LiveLoopTests.swift) | 10 | [loop_tests.blood](tests/loop_tests.blood) | partial | Startup, forced refresh, capture failure, consent and cleanup via fake services. No full race matrix. |
| [LiveRequestTests.swift](../Tests/TandemCoreTests/LiveRequestTests.swift) | 12 | [planner_tests.blood](tests/planner_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Image expiry, refresh, compacted history and read-only schemas. No full live provider sequence. |
| [LiveSettingsTests.swift](../Tests/TandemCoreTests/LiveSettingsTests.swift) | 3 | [settings_tests.blood](tests/settings_tests.blood), [planner_tests.blood](tests/planner_tests.blood) | partial | Capabilities, loopback restriction and CLI option bounds. Persisted live settings migration omitted. |
| [LocalCommandRouterTests.swift](../Tests/TandemCoreTests/LocalCommandRouterTests.swift) | 21 | [routing_tests.blood](tests/routing_tests.blood), [targets_tests.blood](tests/targets_tests.blood), [loop_tests.blood](tests/loop_tests.blood) | partial | Launch, press, shortcuts, scroll, repeat, filters, choice and denial. No real target windows. |
| [LoopTests.swift](../Tests/TandemCoreTests/LoopTests.swift) | 23 | [loop_tests.blood](tests/loop_tests.blood), [routing_tests.blood](tests/routing_tests.blood) | partial | Fake services exercise dispatch, denial, step/time limits, evidence, target drift and stop. No complete race matrix. |
| [NearbySpellingTests.swift](../Tests/TandemCoreTests/NearbySpellingTests.swift) | 3 | [spelling_tests.blood](tests/spelling_tests.blood) | ported | All three fixture groups for word and number boundaries, ambiguous matches and size limits. |
| [RedactionTests.swift](../Tests/TandemCoreTests/RedactionTests.swift) | 34 | [redaction_tests.blood](tests/redaction_tests.blood), [observation_tests.blood](tests/observation_tests.blood), [planner_tests.blood](tests/planner_tests.blood), [script_tests.blood](tests/script_tests.blood), [blackout.m](tests/blackout.m) | partial | Recognizer families, JSON, AX, truncation and synthetic JPEG masks. No full fixture or native snapshot matrix. |
| [SpeechEndpointTests.swift](../Tests/TandemCoreTests/SpeechEndpointTests.swift) | 11 | [routing_tests.blood](tests/routing_tests.blood), [speech_tests.blood](tests/speech_tests.blood), [app_tests.blood](tests/app_tests.blood) | partial | Frame timing, late cues, revisions, noise and withdrawn transcripts. No real PCM or spoken fixtures. |
| [SpokenRepliesTests.swift](../Tests/TandemCoreTests/SpokenRepliesTests.swift) | 3 | [speech_tests.blood](tests/speech_tests.blood) | ported | All three cases for labels and code, silence and legacy settings. No audible output asserted. |
| [StreamingPlannerTests.swift](../Tests/TandemCoreTests/StreamingPlannerTests.swift) | 24 | [planner_tests.blood](tests/planner_tests.blood), [loopback.py](tests/loopback.py) | partial | SSE, streaming fallback, redirects, multiple-call refusal and provider-specific retry state. DeepSeek controls tested with constructed requests only. |
| [VisionBenchmarkTests.swift](../Tests/TandemCoreTests/VisionBenchmarkTests.swift) | 3 | [benchmark_tests.blood](tests/benchmark_tests.blood) | partial | Fixed payload, validated answers, optional token metrics, medians, malformed bounds and remote refusal. No exact Swift error row comparison. |
| [VisualProbeTests.swift](../Tests/TandemCoreTests/VisualProbeTests.swift) | 1 | [probes.m](tests/probes.m), [benchmark_tests.blood](tests/benchmark_tests.blood) | ported | 32 generated JPEG cards, opt-in local model recognition, scores and medians. Only fixture generation and request encoding verified here. |

### TandemMCPTests

| Swift file | Swift tests | Blood or native files | Status | Scope and gaps |
|---|---:|---|---|---|
| [CLIToolListTests.swift](../Tests/TandemMCPTests/CLIToolListTests.swift) | 1 | [protocol_tests.blood](tests/protocol_tests.blood), [stdio.py](tests/stdio.py), [reference.py](tests/reference.py) | ported | All 19 signatures and order compared against the Swift executable. |
| [DesktopFeedbackTests.swift](../Tests/TandemMCPTests/DesktopFeedbackTests.swift) | 1 | [input_tests.blood](tests/input_tests.blood), [probes.m](tests/probes.m) | partial | Target rectangle plus opt-in nonactivating marker, key-window and dismissal checks. Different overlay geometry. Visible check not run. |
| [ShutdownTests.swift](../Tests/TandemMCPTests/ShutdownTests.swift) | 5 | [signals.py](tests/signals.py) | partial | EOF, SIGINT, SIGTERM, active and queued cancellation, ID typing and reuse. No suspended script or modal-loop case. |
| [StdioTests.swift](../Tests/TandemMCPTests/StdioTests.swift) | 6 | [protocol_tests.blood](tests/protocol_tests.blood), [stdio.py](tests/stdio.py), [signals.py](tests/signals.py), [reference.py](tests/reference.py) | partial | Real stdio, cancellation and in-memory requests. No SDK client or complete malformed-request matrix. |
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
