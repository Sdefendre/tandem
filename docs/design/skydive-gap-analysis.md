# Skydive and Tandem on macOS

**Baseline · 14 December 2026 · [Tandem v0.1.0][release]**

Tandem can plan a step, ask for consent, dispatch a tool and show a result. The menu bar’s **Stop Task** command can cancel a run even when the panel is hidden. Pressing the start shortcut again toggles the panel while the agent keeps working. Skydive’s [launch post][launch] and [Help Center][help] disagree about the second press. Our first priority for Tandem is to make the shortcut itself stop an active run.

> **16 December update.** The comparison below preserves the original release baseline. The [desktop integration checks](../research/desktop-check-2026-12-16.md) cover subsequent work on voice submission after a pause, Guide and Act, follow-ups, revision and read-only window vision. See the [panel guide](../../README.md#using-the-panel) for current controls.

## How to read the comparison

The product rows use OpenAI’s [launch post][launch], [feature guide][guide] and [Mac setup instructions][help], plus [The Verge’s launch report][verge]. The video rows use the supplied scene notes separately. They describe a design reference, with no assumption that the scenes shipped.

The [Mac mini verification record][record] covers real Qwen runs, including failed attempts. The desktop was locked. Accessibility and Screen Recording were unavailable to both binaries. The app exported its own views with AppKit. A separate [MacBook Pro recording][macbook] shows the panel on an unlocked Mac at commit `1b0657f`. It covers only `list_apps` and uses scripted keystrokes. The [release checks][ci] built the package, ran Swift tests and verified the app bundle.

- **has** means a working code path with a recorded result or a repeatable test for that specific capability.
- **partial** means the code covers only part of the behavior or still lacks a relevant test, such as a run on an unlocked desktop.
- **missing** means the named capability has no implementation or, for performance, no comparable measurement.

The implementation plan uses paths relative to `Sources/TandemCore/`. The prefix `App/` stands for `Sources/TandemApp/`. Paths starting with `Tests/` are relative to the repository root.

## Product behavior

| Capability | Skydive (with source) | Tandem status | Evidence in Tandem | Gap |
| --- | --- | --- | --- | --- |
| Mac application | Part of ChatGPT for macOS. [Launch][launch] | has | [TandemApp.swift][app] · `TandemMain`, [bundle probe][app-perms] | Tandem runs independently from the menu bar. ChatGPT integration is unnecessary. |
| Start from an icon | In-app and Dock entry points. [Launch][launch] | partial | [TandemApp.swift][app] · `MenuContent`, [bundle-app.sh][bundle] · `LSUIElement` | A menu item opens the panel. There is no persistent Dock launcher. |
| Start by shortcut | Control–Space by default. [Help][help] | partial | [HotKey.swift][hotkey] · `HotKeySpec`, `HotKey.register` | Configurable Control–Option–Space. Registration and repeat presses need a physical keyboard test. |
| Typed request | Accepts written instructions. [Guide][guide] | has | [CLI.swift][cli] · `CLI.main`, [completed note][note] | CLI text reached a real model. The panel submit path ran programmatically. Physical field entry is unverified. |
| Spoken request | Accepts voice input. [Guide][guide] | partial | [Speech.swift][speech] · `AppleSpeechTranscriber.start`, [AppModel.swift][model] · `toggleListening` | Apple Speech produces a draft requiring submission. No live microphone run was verified. |
| Screen perception | Sees the working desktop. [Launch][launch] | partial | [UITree.swift][tree] · `AXReader.snapshot`, [Input.swift][input] · `Input.capture`, [capture failure][capture] | Pruned Accessibility text and approved still images. Only fixture traversal was verified. |
| Continuous screen video | Streams the desktop while actions execute. [Launch][launch] | missing | [Input.swift][input] · `Input.capture` | One ScreenCaptureKit image per request. No frame stream or transport. |
| Microphone stream to the model | Voice mode supplies audio directly to the model. [Launch][launch] | missing | [Speech.swift][speech] · `AudioTapBridge.append`, [ChatPlanner.swift][chat] · `next` | The speech recognizer consumes audio. The planner gets text. |
| Acting during speech | Can begin before the speaker finishes. [Guide][guide] | missing | [AppModel.swift][model] · `submit`, `stopListening` | Submission ends dictation before the run starts. |
| Switch input modes | Voice and typing can alternate in one session. [Launch][launch] | partial | [AppModel.swift][model] · `toggleListening`, [Panel.swift][panel] · `PanelView.body` | Dictation appends to a typed draft before submission. The input controls disappear during a run. Live microphone use remains unverified. |
| Follow-up instructions | Accepts corrections while working. [Guide][guide] | missing | [AgentLoop.swift][loop] · `AgentLoop.run`, [ChatPlanner.swift][chat] · `observe` | One initial goal. Later messages carry tool results, with no channel for revised intent. |
| App navigation | Opens and works across apps. [Launch][launch] | partial | [TextEdit launch][textedit], [Finder request][finder], [Safari visit][safari] | Processes started and Finder accepted a request. The login window retained focus. |
| Click controls | Can click while you watch. [Guide][guide] | partial | [MacExecutor.swift][mac] · `execute`, [Input.swift][input] · `click` | AXPress and coordinate clicks exist. No observed control-state change on a real desktop. |
| Type into other apps | Enters text in the target app. [Guide][guide] | partial | [MacExecutor.swift][mac] · `execute`, [Input.swift][input] · `post` | Supports AX value replacement and Unicode key events. Needs independent readback in the intended field. |
| Targeted scroll | The [guide][guide] mentions scrolling during speech without specifying how to target it. | missing | [Tools.swift][tools] · `Tool.all`, [Input.swift][input] · `shortcut`, [Contracts.swift][contracts] · `Policy.reason` | Tandem can send arrow keys. The focused control decides whether to scroll or move the selection. No tool specifies a scroll target and distance. |
| On-screen text | Can respond over the workspace. [Launch][launch] | partial | [Panel.swift][panel] · `TrailView`, [Mac mini export][trail], [MacBook Pro recording][macbook] | Both runs show replies inside the panel’s trail. The unlocked recording is cropped to the panel. Tandem cannot place a reply independently beside a control. |
| Drawings and teaching | Can circle a control to teach a task such as using layer masks. [Launch][launch] | partial | [Callout.swift][callout] · `Marker`, `Callout.show` | A short-lived target marker exists. No selectable circle, freehand drawing or persistent instruction. |
| Annotation colors | Can change text and background colors on request. [Launch][launch] | missing | [Callout.swift][callout] · `Marker.body` | Fixed foreground and background styles. |
| Take over with physical input | Moving the mouse or typing elsewhere takes control. [Guide][guide] | missing | [AppModel.swift][model] · `installEscapeMonitors`, [Input.swift][input] · `move` | Escape detection and app identity checks do not yield to ordinary user input. |
| Resume after a pause | Can resume when the user pauses. [Guide][guide] | missing | [AgentLoop.swift][loop] · `AgentLoop.run` | No paused state or fresh target check on resumption. |
| On-screen Stop | Stops the current task. [Help][help] | partial | [Running panel][during], [AppModel.swift][model] · `stop`, [LoopTests.swift][loop-tests] · `testStop` | Button rendered and cancellation tested. A physical click during execution remains unverified. |
| Double Escape | Two presses within one second stop the task. [Guide][guide] | partial | [AppModel.swift][model] · `escapePressed`, [HotKey.swift][hotkey] · `isUserEscape` | Timing logic exists. Global delivery from another app needs Accessibility and live testing. |
| Stop with start shortcut | The [launch post][launch] says pressing the shortcut again ends the session. The [Help Center][help] describes minimizing the interface and lists Stop separately. | missing | [AppModel.swift][model] · `launch`, `togglePanel`, `hidePanel`, `stop`, [TandemApp.swift][app] · `TandemMain`, `MenuContent` | The shortcut toggles the panel. During a run the menu bar icon changes and **Stop Task** calls `stop()` even with the panel hidden. This command requires no Accessibility grant. |
| Permission setup | Requires screen capture and control grants, plus microphone for voice. [Help][help] | partial | [Permissions view][permissions], [app probe][app-perms], [CLI probe][cli-perms] | Status checks work. Grant, relaunch and revocation need a human test. Apple Speech also needs a separate grant. |
| Sensitive-action review | Pauses for review before some sends and permanent deletions. [Launch][launch] | has | [Contracts.swift][contracts] · `Policy.reason`, [approval tests][loop-tests] · `testConfirmationGateAndTrail`, [declined script][declined] | Per-call approval works in tests and the CLI. No real message or file deletion was used to test it. Physical panel review is unverified. |
| Custom instructions | User rules can steer behavior. [Guide][guide] | partial | [CLI.swift][cli] · `CLI.main`, [SettingsView.swift][settings] · `SettingsView.body`, [ChatPlanner.swift][chat] · `init`, [CLI example][local-model] | The CLI’s `--instructions` flag and the editor set `Settings.instructions`. The planner appends it to the system message. No test or [run record][record] verifies the outgoing instructions or the editor. |
| Mouse speed | Adjustable cursor pace. [Guide][guide] | missing | [Input.swift][input] · `Input.move` | Fixed 18-step movement with 15 ms waits. |
| Keep focus | Offers a focus preference for typing while other apps are controlled. [Guide][guide] | missing | [AppModel.swift][model] · `handFocusToTarget` | Hands focus back to the target. No setting or active-run composer. |
| Memory reset | Offers a memory reset control. [Guide][guide] | missing | [MacExecutor.swift][mac] · `Agent.run`, [ChatPlanner.swift][chat] · `messages` | Each run starts a new planner. No persistent agent memory to reset. Provider retention is separate. |
| Model and speed tiers | GPT-6 family with Default and Fastest choices. [Launch][launch] | missing | [Contracts.swift][contracts] · `Settings`, [local run][default-run] | Local Qwen or a configurable compatible model. No equivalent proprietary tiers. |
| Listening usage | Listening consumes allowance even during silence. [Guide][guide] | missing | [Speech.swift][speech] · `start`, [ChatPlanner.swift][chat] · `next` | No listening allowance meter. Provider and speech-service costs depend on configuration. |
| Response speed | OpenAI advertises over 10×. [The Verge][verge] reports 17×. [OpenAI][launch] specifies 17× Default and 26× Fastest for visual response to a click target. | missing | [CLI.swift][cli] · `log`, [sample timestamps][running] | Second-resolution events cannot establish perception-to-click latency. No comparable benchmark. |
| End-to-end task time | Reported OSWorld 2.1 time was about 2 minutes per task versus 11 previously. [Launch][launch] · [The Verge][verge] | missing | [Verification record][record] | No matched evaluation of elapsed time and success rate. The response-speed multipliers above cannot be applied to complete tasks. |

## Concept video

These rows refer only to the **14 December concept-video notes** supplied with this project. Scene numbers follow the supplied sequence. A general script runner does not establish that a workflow works. The absence of a confirmation or permission dialog in a cut is no reason to remove it.

| Capability | Skydive (with source) | Tandem status | Evidence in Tandem | Gap |
| --- | --- | --- | --- | --- |
| Voice-only invocation | Speaking appears to summon the interface. Video UI notes | missing | [TandemApp.swift][app] · `MenuContent` | Explicit invocation is required. There is no ambient wake word. |
| Listening pill | Top-center waveform, Listening label, square stop glyph, no live transcript. Video UI notes | partial | [Idle][idle], [running][during], [Panel.swift][panel] · `Signal` | Real non-voice states were exported. No live Listening capture. |
| Element callout | Ringed dot, leader line and white summary. Video UI notes | partial | [Callout.swift][callout] · `Callout.show`, [UITree.swift][tree] · `AXReader.center` | Click-through marker fades after about 1.5 seconds. Placement and pass-through need a real AX target. |
| Hybrid pointer and direct actions | Visible travel interleaved with direct operations. Video control notes | partial | [Input.swift][input] · `move`, [verified note][note], [approved arithmetic][math] | Direct paths worked. Smooth pointer motion remains unobserved. |
| Calendar summary | Explains an event. Scene 1 | missing | [Permissions.swift][permission-report] · `Permissions.report`, [UITree.swift][tree] · `AXReader.snapshot`, [consent probe][events] | Tandem checks calendar authorization and can inspect generic UI text. It has no event reader or summary workflow. The Calendar automation probe required consent. |
| Drag to reschedule | Moves an event to tomorrow. Scene 2 | missing | [Input.swift][input] · `click`, [Tools.swift][tools] · `Tool.all` | No mouse-down, drag and release sequence or date verification. |
| Recipe to Reminders | Reads handwriting through a webcam and creates a checklist. Scene 3 | missing | [Input.swift][input] · `capture`, [Tools.swift][tools] · `Tool.all` | No camera input or checklist driver. |
| Playlist playback | Starts music in Spotify. Scene 4 | missing | [MacExecutor.swift][mac] · `open`, [ScriptRunner.swift][scripts] · `run` | App launch and AppleScript are generic. No Spotify playlist selection or playback workflow exists, and no run verified playback. |
| Mail triage | Highlights and summarizes unread messages. Scene 5 | missing | [UITree.swift][tree] · `AXReader.snapshot`, [Callout.swift][callout] · `Callout.show`, [consent probe][events] | Tandem can inspect UI text and show one transient marker. It has no workflow to select, rank or summarize unread mail. Mail was closed during the probe. |
| Safari link sequence | Follows a mail link and selects map and terrain controls. Scene 6 | partial | [Safari trail][safari], [WorkspaceActions.swift][workspace] · `run` | Safari launched. No page inspection or link click was verified. |
| Composited chart | A chart appears over Safari. Scene 7 | missing | [Callout.swift][callout] · `Marker` | The marker has no chart renderer or compositor. |
| Dictated draft with screenshot | Attaches a screen image and dictates a reply. Scene 8 | missing | [Input.swift][input] · `capture`, [ChatPlanner.swift][chat] · `observe` | Images feed the planner. No attachment export or verified unsent draft workflow. |
| Sound-triggered automation | Arms a snap-to-send rule. Scene 9 | missing | [Speech.swift][speech] · `AppleSpeechTranscriber` | Dictation has no sound classifier or persistent triggers. |
| Direct editing and preview | Changes a shader with a live preview. Scene 10 | missing | [WorkspaceActions.swift][workspace] · `createNote`, [verified note][note] | The file tool creates a new temporary text file and refuses to overwrite it. It cannot edit an existing shader or show a live preview. |
| Cropped clip attachment | Records a three-second region and attaches it. Scene 11 | missing | [Input.swift][input] · `capture` | Single-frame capture only. No video encoder or attachment path. |
| Gesture-authorized send | A snap sends the draft. Scene 12 | missing | [Contracts.swift][contracts] · `Policy.reason`, [Panel.swift][panel] · `HumanClickButton` | Deliberately excluded. A gesture must never substitute for explicit review. |

## Ranked implementation plan

Each estimate is **user impact × feasibility**, both on a 1–5 scale. Impact 5 affects control or trust on almost every run. Feasibility 5 fits the existing architecture and has a short test path. At equal scores, prioritize preventing unintended actions, then dependencies shared by later work. The scores are engineering judgments.

1. **Make the start shortcut stop a run — 5 × 5 = 25.** Someone pressing the shortcut to cancel could accidentally hide the trail while Tandem keeps acting. Give the shortcut the same cancellation behavior as **Stop Task**. In `App/AppModel.swift`, route `HotKey.onPress` to `stop()` during a run, `stopListening()` during dictation and `togglePanel()` when idle. Keep the menu’s visibility control separate and update the shortcut labels in `App/TandemApp.swift` and `App/SettingsView.swift`. **Verify** with a physical shortcut from another app during a scripted wait and during review, with the panel visible and hidden. One press must cancel, decline any pending approval and prevent the next tool. Repeat with the menu command, double Escape and the visible Stop button.
2. **Verify the intended window and outcome — 5 × 4 = 20.** Add `TargetSnapshot.swift` to capture the app PID, focused AX window and control identity. In `MacExecutor.swift` and `WorkspaceActions.swift`, recheck before dispatch and distinguish accepted requests from observed results. Use AX notifications or bounded readback with the existing consent rules. **Verify** on an unlocked Mac with disposable TextEdit text, Finder Downloads and a local Safari fixture. Check text, folder and destination independently. Switch windows within the same app during review and require a safe stop. Test both permission denial and manual grant.
3. **Yield immediately to the user — 5 × 4 = 20.** Add `App/InputMonitor.swift` with local and global AppKit event monitors. Ignore Tandem-generated events and clicks on its own controls. Check a shared pause state between tools in `AgentLoop.swift`, before each pointer step in `Input.swift` (`Input.move`) and before each Unicode scalar in `MacExecutor.swift` (`MacExecutor.execute`, `.typeText`). On idle, discard stale actions, inspect the target again and require fresh consent for sensitive work. **Verify** with injected events and a real mouse and keyboard. No agent input may follow takeover during the pause. Stop must still work and a changed window must prevent automatic continuation.
4. **Measure response and completion separately — 4 × 5 = 20.** Add `RunMetrics.swift` using `ContinuousClock` and optional `OSSignposter` intervals around planning, dispatch, approval and observed completion. Store durations and tool names only. **Verify** on repeated runs of the three fixtures above with a fixed model and hardware. Report median and p95 response time, total time, approval time and independently checked success rate. Label these local measurements. Any OSWorld comparison requires the same tasks and scoring protocol.
5. **Add cursor pacing and accessible callouts — 4 × 4 = 16.** Expose pointer duration, annotation colors and reduced motion in `Contracts.swift` and `App/SettingsView.swift`. Pass the duration to `Input.move`. Add `Action.annotate(id:)` in `Contracts.swift` and its schema and decoder in `Tools.swift`. In `MacExecutor.swift`, validate the target against the latest approved AX snapshot. Reject stale IDs. Extend the highlight callback through `App/AppModel.swift` to pass the element’s frame to `App/Callout.swift` for a click-through circle. Keep inspection approval in `Policy.reason`. Drawing locally needs no further approval because it sends no input to apps or new screen content to the model. **Verify** that teaching draws without moving the pointer, clicking, typing or changing an AX value. Test stale IDs and check placement, contrast, timing and click-through behavior on two displays with different scaling.
6. **Accept corrections while running — 5 × 3 = 15.** Add `SessionInput.swift` using `AsyncStream`. Keep a composer in `App/Panel.swift` and feed new text or final dictation from `App/AppModel.swift` to `ChatPlanner.swift`. Cancel obsolete proposals, invalidate pending approvals and restore the intended target before sending input. **Verify** by changing a destination during a delayed plan and again during review. Only the revised destination may be opened. Repeat voice-to-text and text-to-voice with a real microphone.
7. **Support bounded scrolling and dragging — 4 × 3 = 12.** Extend `Tools.swift`, `Contracts.swift`, `Input.swift` and `MacExecutor.swift` with typed scroll and drag actions. Prefer AX scroll actions. Require reviewed endpoints for a drag and always post mouse-up on cancellation. **Verify** in a disposable list and calendar-like test window. Read back the final row or date, interrupt midway and check the pointer is released. A live Calendar check would use only a throwaway event with separately approved cleanup.
8. **Prove multi-app tasks with safe fixtures — 4 × 3 = 12.** Create `Tests/TandemCoreTests/Fixtures/` at the repository root and add an opt-in macOS integration harness. Exercise a local HTML map, a synthetic inbox and a temporary document through `MacExecutor.swift`. Extend `WorkspaceActions.swift` for user-selected file edits with a reviewed diff and atomic write. **Verify** link state, unread selection and saved bytes from the destination apps. A screenshot attachment test must produce an unsent draft without recipients, with explicit approval for attachment and disposal.
9. **Prototype opt-in live perception — 5 × 2 = 10.** Add `LiveObservation.swift` and a provider protocol separate from Chat Completions. Use a window-scoped ScreenCaptureKit `SCStream` and an explicit microphone session. Bound buffers, show a capture indicator and expose elapsed listening time. Allow speculative planning on partial speech, withhold consequential actions until intent is stable and keep approval mandatory. **Verify** with a local test receiver, a spoken correction and a revoked grant. Check first-response latency, dropped frames and that no further audio or frames leave after Stop.

A persistent memory system would add a new privacy obligation. Keep per-run history ephemeral unless a concrete cross-session use case justifies storage, inspection and deletion controls.

## Out of scope for now

Webcam capture, finger-snap or gesture triggers, faked compositing, Windows support and proprietary model tiers are excluded. The local priorities are safe control, observable results and an interface the user can interrupt.

## Sources

- [OpenAI, *Meet Skydive*][launch], 14 December 2026. Launch behavior, architecture, response speed, OSWorld results and review policy.
- [ChatGPT Learn, *Skydive*][guide], consulted 14 December 2026. Voice, text, takeover, usage and settings.
- [OpenAI Help Center, *Using Skydive on your Mac*][help], consulted 14 December 2026. Setup, default shortcut, minimizing the interface and stopping a task.
- [The Verge, *OpenAI claims ChatGPT will use your computer faster than you can with Skydive*][verge], 14 December 2026. The report attributes these measurements to OpenAI.
- Project-supplied video review, 14 December 2026. UI and control notes plus twelve numbered scenes. The scene descriptions above are illustrative.

[launch]: https://openai.com/index/meet-skydive/
[guide]: https://learn.chatgpt.com/docs/features/skydive
[help]: https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac
[verge]: https://www.theverge.com/ai-artificial-intelligence/1055846/openai-skydive-chatgpt-computer-use
[release]: https://github.com/Sdefendre/tandem/releases/tag/v0.1.0
[ci]: https://github.com/Sdefendre/tandem/actions/runs/49427047561
[app]: ../../Sources/TandemApp/TandemApp.swift
[hotkey]: ../../Sources/TandemApp/HotKey.swift
[panel]: ../../Sources/TandemApp/Panel.swift
[model]: ../../Sources/TandemApp/AppModel.swift
[settings]: ../../Sources/TandemApp/SettingsView.swift
[callout]: ../../Sources/TandemApp/Callout.swift
[cli]: ../../Sources/TandemCLI/CLI.swift
[chat]: ../../Sources/TandemCore/ChatPlanner.swift
[contracts]: ../../Sources/TandemCore/Contracts.swift
[permission-report]: ../../Sources/TandemCore/Permissions.swift
[loop]: ../../Sources/TandemCore/AgentLoop.swift
[mac]: ../../Sources/TandemCore/MacExecutor.swift
[workspace]: ../../Sources/TandemCore/WorkspaceActions.swift
[tools]: ../../Sources/TandemCore/Tools.swift
[tree]: ../../Sources/TandemCore/UITree.swift
[input]: ../../Sources/TandemCore/Input.swift
[speech]: ../../Sources/TandemCore/Speech.swift
[scripts]: ../../Sources/TandemCore/ScriptRunner.swift
[loop-tests]: ../../Tests/TandemCoreTests/LoopTests.swift
[bundle]: ../../scripts/bundle-app.sh
[record]: ../evidence/2026-12-14-mac-mini/README.md
[macbook]: ../evidence/2026-12-14-macbook-pro/README.md
[local-model]: ../../README.md#local-model
[app-perms]: ../evidence/2026-12-14-mac-mini/app-permissions.json
[cli-perms]: ../evidence/2026-12-14-mac-mini/cli-permissions.json
[permissions]: ../evidence/2026-12-14-mac-mini/permissions.png
[idle]: ../evidence/2026-12-14-mac-mini/panel.png
[during]: ../evidence/2026-12-14-mac-mini/during.png
[trail]: ../evidence/2026-12-14-mac-mini/trail.png
[note]: ../evidence/2026-12-14-mac-mini/note-finished.jsonl
[math]: ../evidence/2026-12-14-mac-mini/arithmetic.jsonl
[declined]: ../evidence/2026-12-14-mac-mini/math.jsonl
[events]: ../evidence/2026-12-14-mac-mini/apple-events.txt
[capture]: ../evidence/2026-12-14-mac-mini/app-capture.txt
[textedit]: ../evidence/2026-12-14-mac-mini/textedit.jsonl
[finder]: ../evidence/2026-12-14-mac-mini/finder.jsonl
[safari]: ../evidence/2026-12-14-mac-mini/safari.jsonl
[running]: ../evidence/2026-12-14-mac-mini/running-final.jsonl
[default-run]: ../evidence/2026-12-14-mac-mini/default-model.jsonl
