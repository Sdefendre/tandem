# Skydive replication plan for Tandem

> **16 December update.** This plan records the initial proposals. The [desktop checks](desktop-check-2026-12-16.md) track implementation and test results, including the limits of the voice and vision measurements.

**Inference** — Build live screen capture with change detection and downsampling first. Test whether a local vision-language model (VLM) can identify a changed control before the next change. Keep it read-only until takeover works.

**Documented** — OpenAI [launched Skydive][launch] in ChatGPT for macOS on December 14, 2026. The [launch post][launch] credits the GPT-6 model family. The [system card, section 10.1][card] identifies GPT-6.1 Terra as the model Skydive uses. The sources describe media streams and controls but leave the Mac APIs, protocol, scheduling and cache policy unspecified.

Labels cover each paragraph, list or table. **Documented** cites behavior or code. **Decision** records the owner’s implementation order. **Inference** ranks proposals within each capability and in the [overall plan](#ranked-implementation-plan).

## 1. Speed

**Documented** — The [launch post][launch] says “over 10× faster” than existing ChatGPT computer use. For **time from seeing new information to clicking**, OpenAI reports 17× on Default and 26× on Fastest against GPT-6.1 Terra on the old Fast tier. Absolute response latency is **not stated**. On **OSWorld 2.1**, OpenAI reports similar accuracy and about 2 minutes per task versus 11. [Emma Roth, The Verge, December 14][verge] reports “17 times the speed” and the separate task times. [OpenAI][launch] credits streaming audio and images plus a rebuilt control layer.

**Inference** — Skydive could overlap perception with execution to cut a screenshot round trip. Its use of tool streaming, batching or KV caching is unconfirmed.

**Documented** — [ChatPlanner.next](../../Sources/TandemCore/ChatPlanner.swift) buffers the reply and disables parallel calls. [Tool.decode](../../Sources/TandemCore/Tools.swift) validates one named action. [llama-server][serverpin] supports common-prefix KV caching with `cache_prompt`. The separate `--cache-reuse N` option shifts matching chunks of at least N tokens. [This server revision][ccache] disables it for multimodal models.

### **Inference** — Three ways to shorten a turn

1. **Prefer direct tools and Accessibility (AX).** Give a small resident model approved `get_ui_tree` results from [AXReader.snapshot](../../Sources/TandemCore/UITree.swift). Compare a real-time model on identical fixtures. Reserve screenshots for AX gaps. Keep rules and tools stable at the start of the prompt. Test `cache_prompt: true` against false and `--cache-reuse` on compatible text servers only. Caching may save prefill but retain context. AX can miss visual changes.
2. **Stream one call.** Use [URLSession.bytes(for:delegate:)][delta], `RefuseRedirects` and `stream: true`. Assemble [`delta.tool_calls`][ssecanon] by index across server-sent events. Prepare highlight geometry without rendering it. Show the highlight, argument text and review only after successful stream completion, key-echo rejection and acceptance of one reconstructed call by `consume`. Feedback can improve even if dispatch time stays flat.
3. **Batch reads.** Add a bounded `plan` tool such as `list_apps → get_ui_tree`. Adapt `Planner.next` and `observe` for ordered results under one call ID. Run children serially through [AgentLoop.run](../../Sources/TandemCore/AgentLoop.swift), checking `Tool.decode`, `Settings.permits`, `Policy.reason`, target and budget per child. Reject nesting and parallel calls. Drop remaining reads on change, failure or interruption. Fewer turns mean fewer replanning opportunities.

## 2. Live screen video to a local VLM

**Documented** — [OpenAI][launch] describes a “live video feed of the entire desktop” during actions. The [feature guide][guide] pairs live screen video with microphone audio in voice mode. Capture rate, codec, tokens per frame and media latency are **not stated**. Tandem’s [Input.capture](../../Sources/TandemCore/Input.swift) takes one main-display still at JPEG quality 0.75. [MacExecutor.execute](../../Sources/TandemCore/MacExecutor.swift) checks the inspected PID. `ChatPlanner.observe` appends a base64 image to history. [Apple’s FastVLM sample][fastapp] targets macOS 15.2+ while [Tandem](../../README.md) supports 14.

**Inference** — Skydive could sample video independently of the action loop. Approximate this with selected stills. During inference, keep only the newest candidate via `AsyncStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingNewest(1))`. Review each transfer separately, even on loopback.

**Documented** — [`SCContentFilter(desktopIndependentWindow:)`][win] requires an [`SCWindow`][scwindow]. The public [AXUIElement API][axapi] exposes the PID but no direct conversion from `AXUIElement` to `CGWindowID`.

### **Inference** — Shared capture path

Require explicit start, a capture indicator, `CGPreflightScreenCaptureAccess()`, `vision`, `permits("screenshot")` and successful approved AX inspection. Match the reviewed AX window against `SCShareableContent.windows` by `owningApplication?.processID`, bounds in a common coordinate space and title when available. Pass the unique matching `SCWindow` as `window` below. Stop on zero or multiple matches, with no display fallback. This [ScreenCaptureKit][applecap] [configuration][cfg] assumes a 16∶9 fixture. Derive height from the window aspect ratio.

```swift
let c = SCStreamConfiguration()
c.minimumFrameInterval = CMTime(value: 1, timescale: 4)
c.width = 1280
c.height = 720
c.scalesToFit = true
c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
c.queueDepth = 3
c.showsCursor = false
let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window),
                      configuration: c, delegate: sink)
try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: captureQueue)
try await stream.startCapture()
```

- **Select.** In `SCStreamOutput` read `CMSampleBufferGetSampleAttachmentsArray` as `[[SCStreamFrameInfo: Any]]`. Decode [`.status`][status] as `SCFrameStatus`. Skip [`.idle`][fidle], process only [`.complete`][complete] with an image buffer. Use [`.dirtyRects`][frame] as hints. If missing, compare the full frame.
- **Compare.** Lock read-only and shrink luma plane 0 with [`vImageScale_Planar8`][vimage], respecting row stride. Compare mean absolute differences per tile and near small targets against the last keyframe. Test perceptual hash distance as an alternative. Select first, materially changed and fresh post-action frames. Leave verification pending without fresh evidence. Unlock promptly.
- **Review.** Copy the keyframe. In `AgentLoop.run` apply `Policy.reason` to `.screenshot`. Show a frozen preview and bind consent to the exact bytes, window, provider and run. Attach it once to `ChatPlanner.next` as a user image. Invalidate stale reviews and replies. On Stop, revocation or window loss call `stopCapture()`, cancel requests and clear buffers.

### **Inference** — Three model paths on Apple Silicon

1. **llama.cpp first.** Use [libmtmd][mtmdpin] with matched [Qwen3-VL][gguf3] or [Qwen2.5-VL][gguf2] GGUF and projector. Encode with [`CIContext.jpegRepresentation`][vidapi]. Record `jpeg.count` and request size. Downscale before review if over budget. Extract the [`image_url`][serverpin] builder from `observe` with `"data:image/jpeg;base64," + jpeg.base64EncodedString()`. Reuse the transport, testing tool support separately.

   ```sh
   llama-server --host 127.0.0.1 --port 18652 --alias local-vlm --offline --log-disable \
     -m Qwen3VL-2B-Instruct-Q4_K_M.gguf --mmproj mmproj-Qwen3VL-2B-Instruct-F16.gguf
   ```

2. **MLX-VLM sidecar.** Run [`mlx_vlm.server --host 127.0.0.1 --model mlx-community/Qwen2.5-VL-3B-Instruct-4bit`][mlxcanon]. Probe `/v1/chat/completions` with a disposable labeled image and a strict tool fixture. Treat vision-only replies as untrusted observations for the local planner. Easy model swaps cost another process and memory.
3. **Native FastVLM.** Adapt [Apple’s Swift example][fastcontent] with `UserInput(prompt: .text(question), images: [.ciImage(CIImage(cvPixelBuffer: frame))])` and `await model.generate(input)`. Avoid JPEG and HTTP in this path. The trade-off is an MLX dependency and an OS availability check.

| **Documented** model or runtime | Visual tokens per image | Mac latency in the cited configuration |
| --- | --- | --- |
| [Qwen2.5-VL 7B][qwen2] | 4–16,384 default range in the model card | not stated |
| [Qwen3-VL][qwen3doc] | 256–1,280 in the example processor configuration | not stated |
| [SmolVLM-Instruct][smol] | 81 per 384×384 patch. Whole-screen count not stated | not stated |
| [Moondream2 20250414][moontwo] / [mtmd][mtmdpin] | not stated | not stated |
| [MLX-VLM][mlxcanon] | not stated as a runtime constant | not stated for this workload |
| [FastVLM, Table 9, R3][fastpaper] | 256 at resolution 1024, Qwen2 0.5B | M1 Max MacBook Pro, 116.3 ms vision encoding and 50.5 ms estimated LLM prefill |

**Inference** — Measure actual GGUF inputs with [`mtmd_tokenize` and `mtmd_input_chunk_get_n_tokens`][mtmdh] on image chunks. Compare SmolVLM and Moondream on tiny labels before using either for grounding. Measure local latency separately.

## 3. Acting during speech

**Documented** — [OpenAI][launch] streams voice to the model as audio tokens. The [guide][guide] says “It can start clicking, typing, or scrolling while you’re still talking.” [AppleSpeechTranscriber.start](../../Sources/TandemCore/Speech.swift) already requests partial results. [AppModel.toggleListening](../../Sources/TandemApp/AppModel.swift) updates the draft and `submit` stops listening.

**Inference** — Streaming audio could let Skydive plan from incomplete intent. Tandem can approximate that with provisional transcripts. Skydive’s use of a separate recognizer, voice activity detector (VAD) or transcript commit rule is unconfirmed.

### **Inference** — Three speech paths

1. **Apple Speech.** Extend Tandem’s `SpeechTranscriber` callback to emit `(sessionID, revision, text, isFinal)`. On macOS 26+, qualify [`Speech.SpeechTranscriber`][speech] to avoid the local name. Check [locale and assets][analyzer], request [`.volatileResults`][wwdc], pass `AnalyzerInput` buffers to [`SpeechAnalyzer.start(inputSequence:)`][abc] and consume `transcriber.results`. Reuse [`SFSpeechRecognizer` partials][transcribe] and `handleEvent` on older systems. Minimal dependencies, but require [on-device recognition][macsettings] or fall back to typing.
2. **WhisperKit.** Adapt [`AudioStreamTranscriber.startStreamTranscription()`][wkswift]. Replace the unconfirmed suffix, retain confirmed segments, stop with `stopStreamTranscription()`. Local control over models costs downloads and competes with vision for memory.
3. **whisper.cpp.** Feed overlapping PCM windows to [`whisper_full`][wcrun], reconcile repeated words by timestamp and compare [`whisper-stream --step 0`][wc] as a baseline. Port [Silero VAD’s][silero] [`VADIterator`][sileroapi] logic to ONNX Runtime with a trailing silence window. Tunable endpoints cost a C bridge. Compare [Moshi on MLX][voiceloop] for full-duplex audio only. Keep dialogue outside the tool decoder.

**Inference** — Keep Stop and review visible in [`PanelView`](../../Sources/TandemApp/Panel.swift) during dictation. Stream revisions to a cancellable local planner. When partials agree on verb and target, circle an already reviewed control. On *show Save … actually Save As*, erase the circle, cancel the plan and invalidate review. Silence only suggests a boundary. Require final intent and normal approval before external effects or disclosure. Verify interrupted effects before retrying.

## 4. On-screen annotations

**Documented** — [Skydive][launch] overlays text, drawings and annotations, including circles around controls. [Callout.show](../../Sources/TandemApp/Callout.swift) already draws a fading `Marker` in a transparent, click-through panel. Apple calls [`NSWindow.SharingType.none`][share] “A legacy constant that macOS no longer uses.”

**Inference** — A separate surface could track targets without modifying apps. Keep annotations clear of [`FloatingPanel` and `ApprovalCard`](../../Sources/TandemApp/Panel.swift).

### **Inference** — Three renderers

1. **SwiftUI marker.** Extract a validated bounds reader from `AXReader.center`. Pass a rectangle through `MacExecutor.highlight`. Stroke `Path(ellipseIn: rect)` with a caption and leader in `Marker`. Least change, one target at a time.
2. **Per-display [SwiftUI Canvas][canvas].** Let a teaching-only `annotate` tool emit typed text, paths and circles with bounded coordinates, colors and lifetime. Draw across displays, with Clear in the pill. Recompute layout on resize or Space changes.
3. **Core Animation.** Attach [`CAShapeLayer`][shape] and `CATextLayer` to a flipped `NSView`. Update `path` on target movement and remove layers on expiry. Independent animations suit moving targets but require explicit scaling and reduced-motion handling.

**Inference** — Reuse a borderless, nonactivating `NSPanel` per screen, `isOpaque = false`, clear background, [`ignoresMouseEvents = true`][swiftui] and [`[.canJoinAllSpaces, .fullScreenAuxiliary]`][spaces]. Prefer `.floating`. Test [`.screenSaver`][level] only if necessary, keep system prompts clear and avoid relying on [`CGShieldingWindowLevel()`][shield]. For display capture, reuse `Input.capture`’s own-app exclusion or refresh [`SCContentFilter(display:excludingWindows:)`][excl] when panels change. Never rely on `sharingType = .none`.

**Inference** — Convert the rectangle’s top-left and bottom-right corners from [AX coordinates][axpos] to [global AppKit coordinates][appkitcoords] with `g = (x, primary.frame.maxY - y)` using [`NSScreen.screens.first`][screen]. Form one standardized global `CGRect` from those points, then intersect it with each `NSScreen.frame`. For each nonempty intersection `r` on frame `f`, use SwiftUI origin `(r.minX - f.minX, f.maxY - r.maxY)` and size `r.size`. For pixels first invert crop, [content scaling and display scale][screencast], then add the window origin. Drop ambiguous mappings.

**Documented** — [Scratchpad][scratch] uses per-display panels. [SFPoint][pointers] illustrates shapes and fading. [Presentify’s terms][terms] restrict redistribution and deriving source code. **Inference** — Use Presentify only as a visual reference.

## 5. User takeover and Stop

**Documented** — The [guide][guide] says “Move your mouse or start typing in another app to take over.” It allows resumption after a pause and specifies double Escape within one second. The [launch post][launch] also lists Stop and the “same keyboard shortcut for starting a session.” [Mac Help][help] describes the shortcut as minimizing, warns that some actions may continue and notes an Escape exception while editing. [AppModel.launch](../../Sources/TandemApp/AppModel.swift) currently maps `HotKey.onPress` to `togglePanel()`.

**Inference** — The controller could yield on physical input and debounce resumption. Separate pause from cancellation. Route the active run’s shortcut, double Escape and Stop button to one path that cancels work, declines pending approval and ends capture and dictation. Stop never resumes on idle.

### **Inference** — Three input signals

1. **Passive Quartz event tap (`CGEventTap`).** After [preflight][inputpre], use [`CGEvent.tapCreate`][tap] at `.cgSessionEventTap` with [`.listenOnly`][listen] and a run-loop source for motion, drags, buttons, scroll and key events. Retain only event type and time, signal pause immediately and return the event. Broad coverage costs monitoring permission and tap lifecycle handling. Pause if disabled or unavailable.
2. **AppKit monitors.** Extend `installEscapeMonitors` with [`NSEvent.addGlobalMonitorForEvents` and its local counterpart][monitor]. Keep `isUserEscape` active during review. Distinguish Tandem controls from input in other apps and remove monitors at teardown. Easy integration, but delivery depends on AppKit and keyboard access.
3. **Idle clock.** Poll [`CGEventSourceSecondsSinceLastEventType`][idle] via `CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)` and analogous key, button and scroll queries. Use the minimum as a resume check. Cheap, but polling alone cannot reliably attribute events or interrupt a burst. Require manual resume if attribution fails.

**Inference** — In `Input.move/post/click` use [`CGEventSource(stateID: .privateState)`][source] for isolated state. Tag each event with `setIntegerValueField(.eventSourceUserData, value: runTag)`. Ignore an event only when [`.eventSourceUserData`][userdata] matches the run and [`.eventSourceUnixProcessID`][pid] matches Tandem. Unknown input pauses. Tags must never authorize a click. Preserve own-PID rejection in [`isAgentSynthetic`](../../Sources/TandemApp/HotKey.swift) for review.

**Inference** — Increment a generation counter on takeover. Check it before dispatch, each movement or typed scalar and the final click. Complete only Tandem’s outstanding key-up or mouse-up. While review blocks execution, let the user reach the card. Recheck the target after approval. Debounce **resume only** with `ContinuousClock`, resetting on every user event. After quiet, revalidate PID, focused window and control, discard stale proposals and replan with fresh approvals. On changed focus or an uncertain partial effect, stay paused for the user.

## Open-source projects to inspect

| **Documented** repository | **Documented** scope | **Inference** — what to compare |
| --- | --- | --- |
| [trycua/cua][cua] | Desktop drivers, sandboxes and benchmarks | Replay a disposable task in isolation |
| [browser-use][browser] | Browser agent | Compare browser-specific observations with AX |
| [Open Interpreter][openinter] | Current coding agent points to the [classic Python fork][legacyoi] with `--profile os` | Separate desktop tools from general code execution |
| [ByteDance UI-TARS Desktop][tars] (archived) | Multimodal GUI agent | Compare visual target selection |
| [Simular Agent S][agent] | Local Mac sandbox and Ollama option | Compare local task verification |
| [saadkamal/opensky][opensky] · [post][saad] | Cross-platform voice and text control | Study screen and speech updates |
| [StoicEnso/opensky-computer-use][ihusan] · [post][openx] | Background tabs, Mac apps and desktop handoff | Compare explicit takeover |
| [cristicretu/diri][diri] · [2.0 thread][dirix] | Background Mac actions with replay | Compare the action trail without retaining frames |
| [Kevin-Liu-01/Jarhead][jarhead] · [site][jarsite] | Voice control for macOS with an AX-first Swift helper (“hands”) | Compare how background work and screen control share Stop |

### Jarhead

**Documented** — In his [reply to @saadkamal][jarpost] on December 14, 2026 (ET), Kevin Liu (@kevskgs) described Jarhead as an open-source alternative he’d maintained for a couple of months. Jarhead’s [documentation][jarreadme] and source at `2308cfbe` describe the following behavior.

- **Wake and voice.** While Jarhead sleeps, Apple’s on-device recognizer can listen for a wake phrase such as “jarhead.” [Optional wake authentication][jarwake] accepts Touch ID, Apple Watch, the Mac password or a passphrase. Three failed attempts lock the wake gate for one minute. GPT-Live-1 listens while speaking. Saying “stop” interrupts the reply and the work but leaves the session open.
- **Threads.** Each thread uses [a separate instance of the same brain provider][jarthreads] (e.g., Codex, Claude Code, a hosted API or a local model via Ollama, LM Studio or llama.cpp). When the provider [supports parallel threads][jarparallel], up to three named threads can run alongside the main one, each with its own session and budget. The [background lane][jarlanes] can send Apple events, read browser tabs and search the web while the screen lane controls the UI.
- **Controls.** Jarhead uses a Dynamic Island–style panel at the notch or a floating blob if no display has a notch. Each display has a click-through overlay for circles, arrows, rectangles, text and freehand strokes. Ctrl-Option-C lets the user circle a target to ask about it.
- **Policy.** Jarhead runs safe actions, asks once per call that requires confirmation and blocks actions on its refuse list. Scoped grants can cover repeats, but sending, paying, deleting, posting and purchasing always require confirmation. An append-only ledger records each step.

**Documented** — [Jarhead][jarmit] (Copyright (c) 2026 Kevin Liu) and [Tandem](../../LICENSE) both use MIT. Tandem can adapt the ideas and reuse code with Jarhead’s copyright and permission notices intact.

### **Inference** — What Tandem can learn from Jarhead

- **Parallel actions (§§1, 5).** Implement takeover and yield before running background tasks alongside a single screen controller. Give each thread its own approvals and Stop button. Keep a global Stop.
- **Wake word (§3).** After local detection, request Touch ID through LocalAuthentication’s [`LAContext.evaluatePolicy`][wakeauth]. Unlocking a session grants no action approvals.
- **Status and Stop (§§2, 5).** Show live capture status and Stop in the notch island or a floating control on Macs without a notch.
- **Annotations (§4).** Use [Jarhead’s overlay shapes][jarshapes] to test placement and click-through across displays.
- **Partial speech (§3).** Test Jarhead’s [120 ms prefire window][jarprefire] for previewing a circle when the partial transcript stabilizes. Cancel on correction. Wait for final intent and approval before acting.

## Ranked implementation plan

**Documented** — The [gap analysis](../design/skydive-gap-analysis.md#ranked-implementation-plan) prioritizes control before faster input. It scores yield (item 3) at 5 × 4 = 20 and live perception with microphone and a separate provider protocol (item 9) at 5 × 2 = 10. [Capture failed](../evidence/2026-12-14-mac-mini/app-capture.txt) on the locked [Mac mini](../evidence/2026-12-14-mac-mini/README.md). The unlocked [MacBook Pro demo](../evidence/2026-12-14-macbook-pro/README.md) exercised only `list_apps`. [Settings.permits and Policy.reason](../../Sources/TandemCore/Contracts.swift) govern individual actions. [Action.reviewText](../../Sources/TandemCore/ActionReview.swift) shows arguments for [HumanClickButton](../../Sources/TandemApp/Panel.swift) or [CLI.approve](../../Sources/TandemCLI/CLI.swift).

**Decision** — Owner instruction (Steve Defendre, December 14, 2026): implement live vision first.

**Inference** — Rank 1 narrows item 9 to a read-only, single-window prototype with no microphone, off by default. Impact 4 reflects the value of seeing changes AX misses, tempered by the need to approve each image. Feasibility 3 credits reuse of the [`image_url` transport in `ChatPlanner.observe`](../../Sources/TandemCore/ChatPlanner.swift). Window matching, unlocked capture and local VLM answers remain unverified. Rank 2 retains the gap analysis’s 5 × 4 because it can protect any interactive run and can extend existing [Escape monitors and cancellation](../../Sources/TandemApp/AppModel.swift). **Yield, revalidation and Stop must land before any accelerated input.**

**Inference** — After the owner’s first item, order by impact × feasibility (1–5 each). Break ties by preventing unintended actions first, then by dependencies shared by later work. Require a fresh click or terminal `y` per gated action. Add default-off settings with backward-compatible decoding in `Contracts.swift` and toggles in [`App/SettingsView.swift`](../../Sources/TandemApp/SettingsView.swift). Paths below are relative to `Sources/TandemCore`, with `App/` and `CLI/` for sibling targets. `+` marks new files.

| Rank · **Inference** | Impact × feasibility | Flag and files | Test and approval boundary | Measure the win |
| --- | --- | --- | --- | --- |
| 1. Live capture → local VLM with change detection and frame downsampling | 4 × 3 = 12 | `liveVision` · `+LiveObservation.swift`, `Input.swift`, `MacExecutor.swift`, `ChatPlanner.swift`, `AgentLoop.swift`, `App/Panel.swift`, `App/AppModel.swift` | Replay static, tiny-edit and stale frames. Require a trusted local model, [`ProviderEndpoint.isLoopback`](../../Sources/TandemCore/ProviderEndpoint.swift) and no redirects. Approve each image even locally. Assert zero sends on refusal or revocation. | Frames selected vs received, bytes, missed changes. Compare live and still capture on time from capture to a correct model answer. Subtract human approval wait and report it separately. |
| 2. Yield, revalidate and stop | 5 × 4 = 20 | `yieldOnInput` · `+InputMonitor.swift`, `AgentLoop.swift`, `Input.swift`, `MacExecutor.swift`, `Permissions.swift`, `App/AppModel.swift` | Test tagged events and physical input while typing and during review. Switch windows within one PID. Never log key contents or reuse approval. Test both stop shortcuts and denial of monitoring access. | Input-to-pause time, stray posts, false pauses, stale resumes |
| 3. AX-first routing and warm text model | 4 × 3 = 12 | `fastPlanner` · `ChatPlanner.swift`, `UITree.swift`, `MacExecutor.swift` | Compare AX controls with a custom canvas. Require review for every tree and image. Isolate caches per run and disable persistence. | Image requests, `cache_n`, prefill time, correct targets |
| 4. Teaching overlay | 3 × 4 = 12 | `teachMode` · `App/Callout.swift`, `UITree.swift`, `Tools.swift`, `Contracts.swift`, `ActionReview.swift`, `MacExecutor.swift` | Test mixed scales, negative origins, full screen, click-through, capture exclusion and zero tool clicks. Use only reviewed observations. | Placement error in points and correct first user clicks |
| 5. Live partial speech | 5 × 2 = 10 | `liveVoice` · `Speech.swift`, `+SessionInput.swift`, `App/AppModel.swift`, `App/Panel.swift`, `AgentLoop.swift`, `ChatPlanner.swift` | Replay corrections, pauses and mic loss. Keep audio local, cancel stale reviews and require finalized intent. | Speech onset to useful preview, wrong commits, correction recovery |
| 6. Stream and prepare proposals | 3 × 3 = 9 | `streamTools` · `ChatPlanner.swift`, `+ToolStream.swift` | Split UTF-8 across packets and arguments across events. Reject late second calls, truncated streams and key echoes before review. | First hint vs validated action latency, invalid calls |
| 7. Bounded sequential batches | 3 × 2 = 6 | `batchReads` · `Tools.swift`, `ChatPlanner.swift`, `AgentLoop.swift`, `CLI/CLI.swift` | Start read-only. Decline child two, exhaust step budget and change focus. Require separate reviews and trail entries. | Turns and time per verified task, abandoned tails |

**Inference** — Extend [`CoreTests`](../../Tests/TandemCoreTests/CoreTests.swift) and [`LoopTests`](../../Tests/TandemCoreTests/LoopTests.swift) with synthetic fixtures. Repeat disposable TextEdit, Finder and local canvas tasks on one unlocked Mac. Pin the display, model build and quantization unless varying that factor. Time with `ContinuousClock`, recording counts and durations only. Report median and p95 for screen change to click, approval wait and total task duration. Verify outcomes independently. Reject faster variants that reduce success or bypass a review.

### Skydive Speech (unranked follow-up)

**Documented** — In his [post][badejo] on December 14, 2026 (ET), Ben Badejo said Skydive lacked spoken replies. He used Codex to build Skydive Speech and was fixing cutoffs as text streamed in. He planned a free release. The post didn’t link to a repository.

**Inference** — Keep spoken replies optional and low priority until users can interrupt Tandem by voice while it speaks. For streaming text-to-speech, buffer text until a sentence boundary arrives, then queue that sentence once as an [`AVSpeechUtterance`][utterance] with macOS’s built-in [`AVSpeechSynthesizer`][synth]. On barge-in or Stop, silence playback immediately and discard queued and incoming text from that reply.

[launch]: https://openai.com/index/meet-skydive/
[card]: https://deploymentsafety.openai.com/gpt-6-1-terra/skydive
[verge]: https://www.theverge.com/ai-artificial-intelligence/1055846/openai-skydive-chatgpt-computer-use
[serverpin]: https://github.com/ggml-org/llama.cpp/blob/6db3c5787faacdde60a9701c62ee6f317bb6f673/tools/server/README.md
[ccache]: https://github.com/ggml-org/llama.cpp/blob/6db3c5787faacdde60a9701c62ee6f317bb6f673/tools/server/server-context.cpp#L1448-L1456
[delta]: https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:)
[ssecanon]: https://developers.openai.com/api/docs/guides/function-calling
[guide]: https://learn.chatgpt.com/docs/features/skydive
[fastapp]: https://github.com/apple-aiml-research/ml-fastvlm/tree/main/app
[win]: https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init(desktopindependentwindow:)
[scwindow]: https://developer.apple.com/documentation/screencapturekit/scwindow
[axapi]: https://developer.apple.com/documentation/applicationservices/axuielement_h
[applecap]: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos
[cfg]: https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration
[status]: https://developer.apple.com/documentation/screencapturekit/scframestatus
[fidle]: https://developer.apple.com/documentation/screencapturekit/scframestatus/idle
[complete]: https://developer.apple.com/documentation/screencapturekit/scframestatus/complete
[frame]: https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo/dirtyrects
[vimage]: https://developer.apple.com/documentation/accelerate/vimagescale_planar8(_:_:_:_:)
[mtmdpin]: https://github.com/ggml-org/llama.cpp/blob/6db3c5787faacdde60a9701c62ee6f317bb6f673/docs/multimodal.md
[gguf3]: https://huggingface.co/Qwen/Qwen3-VL-2B-Instruct-GGUF
[gguf2]: https://huggingface.co/ggml-org/Qwen2.5-VL-7B-Instruct-GGUF
[vidapi]: https://developer.apple.com/documentation/coreimage/cicontext/jpegrepresentation(of:colorspace:options:)
[mlxcanon]: https://github.com/Neywa-Labs/mlx-vlm
[fastcontent]: https://github.com/apple-aiml-research/ml-fastvlm/blob/main/app/FastVLM%20App/ContentView.swift
[qwen2]: https://huggingface.co/Qwen/Qwen2.5-VL-7B-Instruct
[qwen3doc]: https://github.com/QwenLM/Qwen3-VL
[smol]: https://huggingface.co/HuggingFaceTB/SmolVLM-Instruct
[moontwo]: https://huggingface.co/ggml-org/moondream2-20250414-GGUF
[fastpaper]: https://arxiv.org/html/2412.13303v1
[mtmdh]: https://github.com/ggml-org/llama.cpp/blob/6db3c5787faacdde60a9701c62ee6f317bb6f673/tools/mtmd/mtmd.h
[speech]: https://developer.apple.com/documentation/speech/speechtranscriber
[analyzer]: https://developer.apple.com/documentation/speech/speechanalyzer
[wwdc]: https://developer.apple.com/videos/play/wwdc2025/277/
[abc]: https://developer.apple.com/documentation/speech/speechanalyzer/start(inputsequence:)
[transcribe]: https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/shouldreportpartialresults
[macsettings]: https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition
[wkswift]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Audio/AudioStreamTranscriber.swift
[wcrun]: https://github.com/ggml-org/whisper.cpp/blob/master/examples/stream/stream.cpp
[wc]: https://github.com/ggml-org/whisper.cpp/tree/master/examples/stream
[silero]: https://github.com/snakers4/silero-vad
[sileroapi]: https://github.com/snakers4/silero-vad/blob/master/src/silero_vad/utils_vad.py
[voiceloop]: https://github.com/kyutai-labs/moshi/tree/main/moshi_mlx
[share]: https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none
[canvas]: https://developer.apple.com/documentation/swiftui/canvas
[shape]: https://developer.apple.com/documentation/quartzcore/cashapelayer
[swiftui]: https://developer.apple.com/documentation/appkit/nswindow/ignoresmouseevents
[spaces]: https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct
[level]: https://developer.apple.com/documentation/appkit/nswindow/level-swift.struct/screensaver
[shield]: https://developer.apple.com/documentation/coregraphics/cgshieldingwindowlevel()
[excl]: https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init(display:excludingwindows:)
[axpos]: https://developer.apple.com/documentation/applicationservices/kaxpositionattribute
[appkitcoords]: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/CocoaDrawingGuide/Transforms/Transforms.html
[screen]: https://developer.apple.com/documentation/appkit/nsscreen/screens
[screencast]: https://developer.apple.com/videos/play/wwdc2022/10155/
[scratch]: https://github.com/Bisaam/Scratchpad
[pointers]: https://github.com/custsees/pointersDesktop
[terms]: https://presentifyapp.com/terms
[help]: https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac
[inputpre]: https://developer.apple.com/documentation/coregraphics/cgpreflightlisteneventaccess()
[tap]: https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)
[listen]: https://developer.apple.com/documentation/coregraphics/cgeventtapoptions/listenonly
[monitor]: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/MonitoringEvents/MonitoringEvents.html
[idle]: https://developer.apple.com/documentation/coregraphics/cgeventsource/secondssincelasteventtype(_:eventtype:)
[source]: https://developer.apple.com/documentation/coregraphics/cgeventsourcestateid
[userdata]: https://developer.apple.com/documentation/coregraphics/cgeventfield/eventsourceuserdata
[pid]: https://developer.apple.com/documentation/coregraphics/cgeventfield/eventsourceunixprocessid
[cua]: https://github.com/trycua/cua
[browser]: https://github.com/browser-use/browser-use
[openinter]: https://github.com/openinterpreter/openinterpreter
[legacyoi]: https://github.com/endolith/open-interpreter
[tars]: https://github.com/bytedance/UI-TARS-desktop
[agent]: https://github.com/simular-ai/Agent-S
[opensky]: https://github.com/saadkamal/opensky
[saad]: https://x.com/saadkamal/status/2132620847311716805
[ihusan]: https://github.com/StoicEnso/opensky-computer-use
[openx]: https://x.com/ihusanadam00/status/2132524574159843488
[diri]: https://github.com/cristicretu/diri
[dirix]: https://x.com/cristicrtu/status/2132514689686884686
[jarhead]: https://github.com/Kevin-Liu-01/Jarhead
[jarsite]: https://jarhead.kevinliu.studio
[jarpost]: https://x.com/kevskgs/status/2132646838704771278
[jarreadme]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/README.md#what-it-does
[jarmit]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/LICENSE
[jarwake]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/apps/mac/README.md?plain=1#L360-L378
[jarthreads]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/docs/REDESIGN.md?plain=1#L2570-L2580
[jarparallel]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/packages/engine/src/engine.ts#L2194-L2200
[jarlanes]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/packages/engine/src/threads/runner.ts#L12-L18
[jarshapes]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/apps/mac/Sources/Jarhead/UI/Overlay/OverlayAnnotations.swift#L38-L43
[jarprefire]: https://github.com/Kevin-Liu-01/Jarhead/blob/2308cfbeb050a9873c995655d202c730fa3a19e6/README.md?plain=1#L366-L367
[wakeauth]: https://developer.apple.com/documentation/localauthentication/lacontext/evaluatepolicy(_:localizedreason:reply:)
[badejo]: https://x.com/BenjaminBadejo/status/2132626846844158179
[utterance]: https://developer.apple.com/documentation/avfaudio/avspeechutterance
[synth]: https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer
