# Composable architecture for a faster Tandem

**Research snapshot · 14 December 2026, New York · macOS on Apple silicon**

## Summary and scope

**Recommendation (inference).** Keep the Swift executor and the local Qwen server. Give a few exact commands a local route, start reversible planning while the speaker is still talking, and keep the system prompt and tools reusable. For screen tasks, ask Accessibility (AX) first. Run a small vision model only on unresolved, changed regions. Test speculative decoding behind the same planner before making it the default.

The primary measure is **time to the first correct action**. Track tokens, partial transcripts and visible feedback separately. Verify the outcome in the target app. This is a design and source review. No timings were collected or extrapolated from other hardware.

**Verification method.** Read [Tandem][tandem] at `dd4f53b`, its [MIT license][license], [manifest][pkg], [README][readme], [gap analysis][gap], [Mac mini evidence][mini] and the [MacBook Pro follow-up][mbp] on fetched main. Checked upstream repositories through GitHub's license API, read licenses and source files, followed redirects, and checked the named model cards and artifact-specific terms separately. For Apple APIs, checked the documentation and the license inside the sample ZIP. The [sources](#sources) give the repository, license and evidence links. An **(inference)** label applies to its paragraph, list, diagram, section or table column. A card label records the upstream declaration. Training data and transitive dependencies require separate review. **Unverified** means no adequate evidence here. Mac support means an upstream implementation or documented path, with the Tandem run identified separately.

**Parallel work, planned for this baseline.** Use the [streaming tool-call dispatch work][stream], live ScreenCaptureKit capture with downsampling to a local VLM, and the llama-server flags/model benchmark as integration points. Their implementations and sweep matrices belong there. The [Skydive replication plan][plan] on `origin/docs/skydive-replication-plan` (`fc8e4ff`) covers capture configuration, takeover, overlays and control sequencing. This document selects adapters, checks distribution terms and proposes experiments within those constraints. **(inference)** Keep its takeover requirement ahead of accelerated input.

### What exists

| Path | Current behavior |
| --- | --- |
| [Package][pkg] and [contracts][contracts] | Swift tools 6.0, macOS 14 minimum, no package dependencies. `TandemApp` and `tandem` use `TandemCore`. `Agent.run` constructs a `ChatPlanner` and `MacExecutor`. |
| [ChatPlanner][chat] and [Tool][tools] | `next()` posts sorted JSON, filtered tools, `tool_choice` required then auto, and `parallel_tool_calls: false`. It awaits the whole response. `consume` accepts one function call, or terminal text after a tool result. `observe` pairs results by call ID and can attach JPEG data URLs when vision is enabled. |
| [AgentLoop][loop], [ActionReview][review] and [panel][panel] | The loop checks tool permissions and `Policy.reason`, obtains approval where required, checks foreground context after review, executes and observes. The panel shows full arguments and requires a human click. The [CLI][cli] has its own terminal review. |
| [UITree][ax], [MacExecutor][mac] and [Input][input] | `AXReader.snapshot` prunes controls and skips secure fields. `press` and `set_value` use current IDs, owner, window and attributes. The screenshot path requires a prior same-PID inspection attempt and uses `SCScreenshotManager` on the main display. `list_apps` reads `NSWorkspace`, bypassing AX, pixels and pointer delays. |
| [Speech][speech], [AppModel][app] and [Callout][callout] | `SFSpeechRecognizer` already emits partials. The public callback carries a string. Finality is handled internally. The panel updates a draft and submission stops listening. The executor's highlight closure supplies a point and label to a click-through overlay. |

## Wired MVP (inference)

```mermaid
flowchart TB
    Mic[Microphone] --> ASR[Streaming ASR partials]
    ASR --> Intent[Revision and early-commit gate]
    VAD[Silero endpoint hints] --> Intent
    Mic --> VAD
    Typed[Typed goal] --> Intent
    Intent -->|ambiguous or general| P[ChatPlanner]
    Intent -->|exact local intent| Local[Local Planner]
    P -->|OpenAI-compatible chat JSON| LLM[Local llama-server with optional speculation]
    LLM -->|SSE tool deltas| P
    P --> D[Streaming tool-call dispatch]
    D -->|complete validated Action| L[AgentLoop]
    Local --> L
    L --> R{Policy and required approval}
    R -->|permitted and still current| E[MacExecutor AX and CGEvent]
    R -->|declined or stale| Stop[Stop or discard]
    E -->|ActionResult| O[Active planner context]
    O -->|model route| P
    O -->|exact route| Local
    E --> C[Overlay and callouts]
    L --> C
    E -->|approved inspection| AX[AX tree first]
    E -->|approved visual scope| S[ScreenCaptureKit]
    S --> G[Dirty rect and pHash gate]
    G -->|changed area| AX
    AX -->|sufficient| O
    AX -->|unresolved and changed with consent| V[Small local VLM or element parser]
    V -->|element JSON| O
```

**Proposed contracts (inference).** These are adapter designs throughout the document. A proposed JSON wrapper is work for Tandem unless an upstream endpoint is specifically named.

- **Intent.** Add `SpeechEvent(session, revision, range, text, isFinal)` alongside `SpeechTranscriber`. A new `IntentGate` owns one cancellable proposal. Replace revised ranges. Key work by session, revision, tool set and target generation. On correction, Stop, timeout, loss of permission or focus change, discard queued output and any pending approval. Never replay an interrupted action automatically.
- **Plan.** Select a `Planner` in `Agent.run`. A local match yields a typed `Action`, consumes its own `ActionResult` and finishes with a deterministic report limited to what the result confirms. Other goals use `ChatPlanner`. Send chat messages and function schemas with `stream: true` to loopback `POST /v1/chat/completions`. Read SSE `data:` events containing `choices[].delta.tool_calls[]`. Prepare a preview early. Commit only at an explicit successful boundary after checking the entire turn contains one valid call. A closing brace, a draft token or a disconnected socket cannot authorize execution.
- **Execute.** Preserve `Tool.decode`, argument limits, `Settings.permits`, redirect refusal, response checks across fragments, call IDs, cancellation, review text and fresh target checks. Keep the executor and overlay on their existing path. Give inference workers neither approval callbacks nor access to input posting. A failed or ambiguous dispatch requires new observation.
- **Observe.** Add a bounded `ScreenSource` yielding frames and a `Grounder` returning source-tagged elements. Start live observation only after explicit opt-in, a visible capture indicator, `vision`, screenshot permission under `Settings.permits` and a successful reviewed AX inspection. Stop capture and clear buffers on cancellation or revocation. Return approved findings through `ActionResult.text` and `Planner.observe`. Bind each AX or image transfer, including loopback, to a fresh approval for the frozen content, destination, run and window. Keep the default Qwen path text-only. A separate, opt-in local visual capability must preserve the screenshot and AX consent requirements even when it returns only extracted text.

## Ranked components

**Ranking and effort (inference).** For a mix of short typed, spoken and screen tasks on a warm MacBook Pro, rank the time saved before the first correct action, then the time saved on subsequent steps. Exact commands hit only a subset. Screen and voice optimizations have no direct benefit on the typed `list_apps` control. Effort is relative to the planned work. Low means an adapter or server option, medium adds state or native bridging, high adds another model pipeline or runtime.

| Rank | Component | Repo | License | Speed impact | Effort | Integration point |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Exact local commands | [saadkamal/opensky][opensky] | [MIT][opensky-l] | Very high for matches, removes an entire model turn (inference) | Low | Swift port of `local` before `ChatPlanner` |
| 2 | Warm prompt prefix and streamed calls | [ggml-org/llama.cpp][llama] | [MIT][llama-l] | High if repeated prefill or a slow stream tail is observed (inference) | Low | `ChatPlanner` → existing server |
| 3 | Partial speech with endpoint hints | [FluidAudio][fluid] + [Silero][silero] | [Apache-2.0][fluid-l] + [MIT][silero-l] | High for voice if planning overlaps speech without extra endpoint delay (inference) | Medium | `AppleSpeechTranscriber` → `IntentGate` |
| 4 | Changed regions only | [Apple sample][sample] + [OpenCV contrib][phash] | [MIT sample][sample-l] + [Apache-2.0][phash-l] | High on repeated screen reads, skips visual inference (inference) | Medium | `ScreenSource` → AX → `Grounder` |
| 5 | Target-specific EAGLE-3 draft | [SafeAILab/EAGLE][eagle] + [AngelSlim head][angel] | [Apache-2.0 code][eagle-l], [Apache-2.0 head with notices][angel-l] | Potentially medium across model calls, acceptance dependent (inference) | Medium | llama-server behind `ChatPlanner` |
| 6 | AX change notifications | [tmandry/AXSwift][axswift] | [MIT][axswift-l] | Medium on multi-step flows with observable changes (inference) | Medium | `MacExecutor` result verification |
| 7 | History lookup, then independent Qwen draft | [llama.cpp][llama] + [Qwen3-0.6B][draft] | [MIT][llama-l] + [Apache-2.0][draftlic] | Medium to negative on short calls (inference) | Low | Server-only alternatives to rank 5 |
| 8 | Bounded AX traversal | [StoicEnso/opensky-computer-use][sky] | [MIT][sky-l] | Medium on slow or stale windows (inference) | Low | `AXReader.snapshot` |
| 9 | Crop-only descriptions | [SmolVLM][smol] | [Apache-2.0 code][smol-l] and [weights][smolw] | Conditional on AX misses and a larger visual baseline (inference) | Medium | Local `Grounder` |
| 10 | Native inference option | [MLX Swift LM][swiftlm] | [MIT][swiftlm-l] | Uncertain after model loading and contention (inference) | High | Alternate `Planner` or `Grounder` |

## 1. Streaming inference and early exit

The [documented baseline][readme] is [Qwen3-1.7B][target] ([Apache-2.0][targetlic]), [Unsloth Q4_K_M GGUF][targetgg], `llama-server --jinja --reasoning off` on loopback with one parallel slot. The [MacBook Pro run][mbp] used that model. The server [documents][server] chat completions, streaming, function calling and prompt caching. [Metal][metal] is enabled by default on macOS.

**Local capability check.** On the research Mac, `llama-server --version` reported Darwin arm64 build `1579b0254`. Its `--help` lists the draft and n-gram modes below and shows [prompt caching enabled by default][server]. This establishes option availability only. The exact build used for the MacBook Pro recording is unverified.

**Latency breakdown (inference).** A local intent can skip generation. Prefix reuse can shorten prompt evaluation. Drafting targets *generation after prefill*. Streaming can expose a complete call before transport teardown. None of these alone establishes an improvement in time to first token or first valid action. A short function name and empty arguments leave little generation to accelerate.

### Same server, different sources of candidate tokens

| Candidate and terms | Verified mechanism and Mac status | Tandem adapter (inference) |
| --- | --- | --- |
| [llama.cpp][llama] · [MIT][llama-l] | [Server options][server] include `-md`, `--model-draft` and `--spec-draft-model`. [Speculation modes][spec] include `draft-simple`, `ngram-simple`, `ngram-map-k`, `ngram-mod` and `ngram-cache`. `ngram-simple` copies a continuation from token history. Metal runtime verified upstream. | Keep one chat SSE boundary. Try history lookup without extra weights. Compare a separate [0.6B Q4_K_M draft][draftgg] under `-md`. Keep only target-verified tokens. Capture prefix reuse and acceptance when available. |
| [EAGLE and EAGLE-3][eagle] · [Apache-2.0][eagle-l] | EAGLE uses feature prediction. EAGLE-3 uses target hidden features for token prediction. [llama.cpp lists][spec] the [Qwen3-1.7B EAGLE-3 head][angel]. Its [terms][angel-l] list Qwen3-1.7B under Apache-2.0 and separate third-party notices. The upstream training stack and this exact GGUF/Metal pairing are unverified on Mac. | Use llama.cpp's documented conversion with the matching target directory and `--spec-type draft-eagle3`. Maintain the existing HTTP API. Check tokenizer, layer mapping, accepted tokens and tool correctness. Do not add a Python training dependency. |
| [Medusa][medusa] · [Apache-2.0][medusa-l] | Parallel prediction heads and tree verification. The example uses CUDA. Matching 1.7B heads, their licenses and Apple acceleration are unverified. | Research only. A Python worker would accept a rendered prompt and emit verified text via JSON Lines (JSONL). A new `Planner` would have to parse tool calls and reproduce validation. |
| [Lookahead Decoding][look] · [Apache-2.0][look-l] | Jacobi iterations generate n-grams for a separate verification branch without a trained draft. The reference implementation shows CUDA. Mac execution unverified. | Research only. Wrap the Python decoder with the same prompt-in, verified-text-out interface. Benchmark llama.cpp history lookup separately. It uses a different source of proposals. |

**Compatibility check.** The upstream [1.7B file tree][targettok] and [0.6B file tree][drafttok] showed matching Git object IDs for `tokenizer.json` and `tokenizer_config.json`. The [draft model][draft] is [Apache-2.0][draftlic]. **(inference)** Test the pair without changing the target. Compare the actual GGUF token tables, special tokens and rendered call prefix as well. Reject a mismatch. Disable speculation on unsupported builds or when verification costs more than it saves.

### Alternative runtimes

| Runtime and code license | Upstream Apple silicon status | Integration (inference) |
| --- | --- | --- |
| [MLX-LM][mlx] · [MIT][mlx-l] | Apple silicon. [`mlx_lm.server`][mlxserver] implements `--draft-model`, SSE, chat completions and tool formatting. [Generation][mlxgen] implements draft verification. | Python sidecar, MLX checkpoints instead of the current GGUF. Point `ChatPlanner` at its chat endpoint. Probe required/auto tool choice and rejection of parallel calls before enabling. |
| [mistral.rs][mrs] · [MIT][mrs-l] | Metal, prefix caching and tool calling documented. Its [MTP guide][mrsspec] lists specific families for `--mtp-model` or built-in `--mtp`. Built-in heads exclude GGUF. Current Tandem pair unverified. | Rust `mistralrs serve` sidecar with OpenAI chat JSON/SSE. Keep tool execution in Swift. First compare plain inference with identical tool constraints. |
| [mlx-swift][swift], [examples][examples], [mlx-swift-lm][swiftlm] · [MIT][swift-l] / [MIT][examples-l] / [MIT][swiftlm-l] | Native Apple silicon. The examples point to reusable MLXLLM, MLXVLM and MLXLMCommon libraries, including [speculation support][swiftspec] and [SmolVLM2][swiftsmol]. The [LM manifest][swiftpkg] uses Swift tools 6.2. MLX documents Xcode build steps for Metal shaders. | Optional SwiftPM target. Feed messages and tool schemas into a resident model, convert generation events to typed calls, then `Tool.decode`. Gate on a working app **and** CLI shader build. No HTTP on this path. |
| [LM Studio mlx-engine][lms] · [MIT engine][lms-l] | Open-source Python MLX engine with a draft-model demo. The [host API][lmsapi] is separate. Host redistribution rights unverified. | User-run LM Studio on Mac, `ChatPlanner` over chat JSON/SSE. The engine alone needs a host. Verify that the host actually selects the draft path. |
| [Ollama][ollama] · [MIT][ollama-l] | [Metal][ollmetal] and [OpenAI-compatible streaming and tools][ollapi] documented. User-supplied speculative pairing for this model is unverified. | Optional local service on the configured base URL. Reuse chat JSON/SSE. Check its template, tool-choice behavior and cold model loading separately. |

**Boundary decision.** The [parallel branch at `411cb21`][timing] seals a previous call on the next index and can dispatch sequentially. The [replication plan][plan] calls for rejecting a late second call. **(inference)** For this MVP, including speculative voice and visual proposals, use the stricter whole-turn rule above. Treat an index advance as a reason to discard the proposal. An already posted event cannot be undone by a later parse error. Measure any time spent waiting for the terminal event.

**Provider acceptance test (inference).** Require one call ID, correct assembly of fragmented UTF-8 and escaped arguments, an allowed tool and a successful explicit turn boundary. Reject parallel or malformed calls, truncated output and a late second call before executing anything. Exercise required first call, observation ID round-trip, final plain text and Stop. Retain buffered mode for providers without reliable streaming. Never retry after a possible effect.

## 2. Screen changes and lightweight vision

### From pixels to useful context (inference)

1. For an approved window, consume the planned capture worker's `CMSampleBuffer` and `CVPixelBuffer` with [frame metadata][sckmeta]. Keep only the newest complete frame. Attach display, PID, window, scale, content rectangle, timestamp and generation. Exclude Tandem's own windows. On window loss, stop the stream. Keep the separately reviewed still tool available outside live mode.
2. Intersect [`SCStreamFrameInfo.dirtyRects`][dirty] with the tracked region. Compare a grayscale thumbnail hash per changed tile against the last **processed** generation. Union changes across skipped frames. A first frame, missing metadata, dropped history, geometry change or forced refresh invalidates the cache. An unchanged hash may skip expensive vision. It cannot validate a target or suppress an explicit AX refresh.
3. Resolve roles, titles, focus and values with a fresh authorized AX snapshot. If the target is ambiguous, try local [Vision text recognition][ocr] on the affected crop, then a detector or small VLM. Do not infer that inaccessible controls are absent. No visual inference is needed for `list_apps`.
4. Return bounded element JSON such as `{"generation":7,"source":"ocr","label":"Save","box":[12,8,70,26],"space":"cropPixels"}`. Specify `[left,top,right,bottom]` and the model's input transform. Undo padding and resize, add crop offset, convert content pixels to global display points, then recheck the foreground window. Resolve a unique live AX match before proposing `press`. Otherwise offer a separately reviewed `click_at` only on the main display. Discard ambiguous, stale or out-of-bounds candidates.

### Options by boundary

| Project and code terms | Verified function and weight terms | Integration (inference) |
| --- | --- | --- |
| [OpenCV][cv] + [opencv_contrib][phash] 4.x · [Apache-2.0][cv-l] / [Apache-2.0][phash-l] | [`cv::img_hash::pHash`][phash-c] computes a compact DCT-based hash. No learned weights. | In-process Objective-C++ shim over luma bytes → hash and distance. Benchmark against dirty rectangles alone before carrying an extra native binary. |
| [ImageHash][imagehash] · [BSD-2-Clause][imagehash-l] | Python perceptual hashes and distance, no weights. | Offline comparison worker for `ScreenSource` fixtures. Send PNG bytes and return hash text. Calibrate false skips on caret motion, tiny badges and changed digits. Do not assume its hashes equal OpenCV's. |
| [Apple FastVLM][fast] · [custom Apple code grant][fast-l] | Apple silicon export and inference documented. [0.5B weights][fastw] have [Apple research terms][fast-lm] excluding product development and commercial use. | Scientific research only within those terms. For an eligible experiment, use the exported model in a native Swift research harness. Pass the crop as a `CIImage` with a question and return text. Exclude it from product builds and optional product downloads. |
| [Hugging Face SmolVLM][smol] · [Apache-2.0][smol-l] | [256M Instruct][smolw] and [GGUF with projector][smolgg] declare Apache-2.0. [llama.cpp supports SmolVLM][mtmd]. This is image-to-text. | First VLM candidate. Give a separate loopback llama-server the matching GGUF and projector. Send a PNG data URL plus a short question in chat JSON. Return a label or abstention. Never treat caption text as a coordinate. |
| [Moondream][moon] · [Apache-2.0][moon-l] | [Moondream 2][moonw] declares Apache-2.0, shows MPS on Apple silicon and offers `point` and `detect`. [Moondream 3 Preview][moon3] has separate BSL 1.1 terms and a conditional production grant. | Python/MPS `Grounder` wrapper. PNG plus phrase → points or boxes in JSON. Pin v2 and the matching processor. Validate coordinate units with a fixture. |
| [Florence-2-base][flor] · [Transformers implementation][tf] under [Apache-2.0][tf-l] | Microsoft's [checkpoint license][flor-l] is MIT. [Florence-2][florcode] is implemented in Transformers. `<OCR_WITH_REGION>` yields text and quadrilaterals. The exact Mac runtime is unverified. | Local Python worker. Send PNG plus task token. Convert postprocessed quads and labels to crop-space elements. Compare with native Vision OCR before adding it. |
| [Microsoft OmniParser][omni] · root [CC BY 4.0][omni-l] despite the README badge | [V2 model card][omniw] and folder licenses distinguish original [`icon_detect` AGPL-3.0][icon-detect], [`icon_detect_v3` MIT][icon-detect-v3] and [`icon_caption` MIT][icon-caption]. The [loader][omni-code] distinguishes detector paths. | Prefer a small independent Python/TorchScript worker using only the v3 detector. PNG → scored boxes. Join OCR and AX locally. Run the caption model only for unlabeled boxes. Audit runtime dependencies separately. |
| [UIED][uied] · [Apache-2.0][uied-l] | Combines non-text component detection with Google OCR. [Google ScreenAI][screenai] describes screen annotation. A reusable official ScreenAI model repository and license are unverified. | Use UIED's non-text stage in an offline Python worker. PNG → rectangles. Join with local Vision OCR and AX to approximate a screen annotation. Exclude cloud OCR from the local path. |

## 3. Computer-use agents and reusable grounding

**Common adapter (inference).** Treat agent outputs as data. For a Python or Node worker below, use a long-lived subprocess with framed JSONL requests containing a request ID, approved PNG as base64 when needed, dimensions, query and generation. Require a matching ID, generation and explicit coordinate space on replies. Return either candidate elements to `Grounder` or a single candidate name and argument object to `Planner`. Never evaluate generated Python, import another agent's permission policy or convert a foreign element ID directly into a Tandem ID.

| Repo and code license | Verified piece and weights | What to borrow (inference) |
| --- | --- | --- |
| [OS-Atlas][atlas] · [Apache-2.0][atlas-l] | [Base-7B][atlasw] declares Apache-2.0. Its examples return a point or box relative to a 0–1000 coordinate grid. | Python `Grounder`. Send crop and referring phrase, parse the tagged box, divide by the documented grid size, then apply the crop transform. |
| [Aguvis][agu] · MIT in [package metadata][agupkg], repository license file unverified | [CLI][agucli] conditions visual action generation on previous actions and an optional low-level instruction. [7B-720P][aguw] weight license unverified. | Research reference only. Model a Python worker taking an approved image, goal and bounded action history. Parse a single action as data and reject unknown verbs. Do not ship the checkpoint. |
| [ShowUI][show] · [Apache-2.0][show-l] | [ShowUI-2B][showw] declares MIT. Grounding returns relative `[x,y]`. | Python `Grounder`. Multiply the relative point by crop width and height. Compare a point-only response against an AX hit and abstain when targets overlap. |
| [UI-TARS][tars] · [Apache-2.0][tars-l] | [1.5-7B][tarsw] declares Apache-2.0. The Python parser produces structured actions. The [coordinate guide][coords] addresses resized model inputs. | Python worker. Use `parse_action_to_structure_output` on prediction text and geometry. Retain the structured output only. Undo model resizing before comparing to AX. |
| [UI-TARS Desktop][desktop] · [Apache-2.0][desktop-l] | [`@gui-agent/action-parser`][tpkg] exposes [parsing functions][tparser]. No model required to parse. | Feed recorded predictions and dimensions to a Node test worker. Turn accepted and rejected JSON cases into Swift `Tool.decode` fixtures. No desktop client dependency. |
| [CogAgent][cog] · [Apache-2.0][cog-l] | [9B-20241220][cogw] emits grounded operations such as `CLICK(box=...)`. Its [custom license][coglic] includes commercial registration, attribution and use restrictions. | Eligible research only for this evaluation. Python `Grounder` would convert one bounded box from screenshot plus history to JSON. Never run the emitted operation string. |
| [OmniParser][omni] · [CC BY 4.0 root][omni-l] | [Versioned detector and caption licenses][omniw] are separate. It produces element descriptions without choosing a task. | Use the section 2 worker only when a missing control needs a label or box. Offer compact element JSON to `ChatPlanner.observe` after review. |
| [Agent S][agents] · [Apache-2.0][agents-l] | [S2 `OSWorldACI`][aci] separates referring-expression grounding, OCR and coordinate resizing. Model terms depend on provider. | Port the separation to Swift `Grounder`. Pass a phrase and frame reference to the selected local model, return a point with transform metadata. Reuse the Swift executor. |
| [Cua][cua] · [MIT core][cua-l] | [Cua Driver][driver] exposes desktop operations over MCP on stdio. The [perception extension][ext] has separate terms. | Optional read-only JSON-RPC sidecar for comparison. Scope `get_window_state` to the reviewed PID and window. Compare capture-bound region IDs with AX before deciding whether to add a new driver. |
| [Open Interpreter][oi] · [Apache-2.0 current tree][oi-l] | The coding agent and the older Python desktop code differ. The [v0.4.2 mouse module][oldmouse] uses screen coordinates and text/icon lookup under [AGPL-3.0][oldoi]. | Reference only. Compare its text-to-point behavior in an independent fixture process with image and phrase in, point JSON out. Exclude the code execution loop and legacy source from the app. |
| [browser-use][browser] · [MIT][browser-l] | Browser agent with indexed browser interactions, model-written Python and an overlay. The library license is separate from hosted services. | A browser-only Python observation worker could return approved role, name, index and bounds as JSON. Invalidate on navigation. Require an independent live AX match for Mac actions. No REPL in Tandem. |

### Three December 14 posts

Public X post HTML and the author's follow-up for diri identified these repositories. The two OpenSky projects are distinct. Their performance claims are unverified by this thread.

| Post and verified repository | Source finding | Tandem use (inference) |
| --- | --- | --- |
| [Saad Kamal][post1] · [saadkamal/opensky][opensky] · [MIT][opensky-l] | [`app/commands.js`][command] has an anchored local parser for a finite app map, scroll, literal input and other commands. | Port only the matching pattern to a native Swift `Planner`. A whole-string match such as “open TextEdit” can yield `.openApp` after final intent. A new, explicit “list running apps” rule could yield `.listApps`. That rule is a Tandem proposal. |
| [Ihusan Adam][post2] · [StoicEnso/opensky-computer-use][sky] · [MIT][sky-l] | [`AXObservationBudget`][budget] combines an absolute deadline with an `isCurrent` callback. | Adapt this Swift type inside `AXReader.snapshot`. Supply a monotonic deadline and generation check between reads. Return a truncated flag with the tree. A deadline cannot interrupt an AX call already in progress. |
| [Cristi, diri 2.0][post3] · [cristicretu/diri][diri] · [AGPL-3.0][diri-l] | Its [Odin computer-use manager][diricua] configures a Cua driver via MCP. | Study the replay interface. Derive a replay from tool names and result statuses only. Keep raw `AgentEvent` arguments out of storage. If comparing a driver, use upstream Cua's stdio protocol separately. Do not import diri's manager or assume its packaged fork has the upstream license. |

## 4. Native capture, target checks and input

The existing [input path][input] posts CGEvents and animates pointer travel with 18 requested sleeps of 15 ms. The [executor][mac] requests another 180 ms after many actions. These are source constants. Actual elapsed time is unverified. **(inference)** Measure intentional pacing and the time to observable state change before replacing event wrappers. Keep the control and takeover checks in the [replication plan][plan]. No wrapper speedup is established here.

| Source and terms | Verified role | Boundary and decision (inference) |
| --- | --- | --- |
| [Apple ScreenCaptureKit sample][sample] · [MIT in sample ZIP][sample-l] | Display, app and window capture using the system framework. [Frame metadata][sckmeta] includes change hints. The sample license covers sample code. | Swift SDK integration with the planned `ScreenSource`. Read buffer attachments in-process. Pass only selected crops to inference. Check newer sample APIs against macOS 14. |
| [Peekaboo][peek] · [MIT][peek-l] | The project formerly under steipete documents `peekaboo see --app Finder --json` and snapshot-based operations. | Optional CLI comparison behind `Grounder`. Parse JSON elements and snapshot IDs for a disposable window. Treat image files as sensitive. Keep process launch off the per-action path. |
| [AXSwift][axswift] · [MIT][axswift-l] | SwiftPM wrapper over AX. Its [Observer][observer] subscribes by PID and element. | Register for the expected focus or value change before dispatch. Wake `MacExecutor` on a matching notification, read back the actual state and bound the wait. Fall back to bounded polling when unsupported. |
| [Cua Driver][driver] · [MIT manifest][dlic] and [Lume][lume] · [MIT repository][cua-l] | Driver controls host windows. Its optional [extension][ext] identifies an AGPL-3.0-only detector. Lume manages VMs with Apple's Virtualization framework. | Use Driver MCP JSON-RPC for isolated fixture observations. Use `lume run` with a disposable VM name and process status for integration tests. Lume does not supply host clicks. |
| [KeySender][key] · [MIT][key-l] | SwiftPM [CGEvent wrapper][keysrc] supports key sequences posted to a PID or the HID event tap. | Optional adapter for `Input.shortcut` using key codes and modifiers after foreground checks. Keep Unicode input, cancellation and key-up guarantees. Do not introduce background typing. |
| [KeyboardShortcuts][hotkey] · [MIT][hotkey-l] | Registers and records configurable global shortcuts. It does not synthesize input. | Optional SwiftPM UI replacement for hotkey registration only. Named shortcut callbacks → `AppModel`. Preserve the Stop path and human-only approval. |

## 5. Voice to action on partial transcripts

| Source, code and model terms | Verified capability | Integration (inference) |
| --- | --- | --- |
| [Apple SpeechAnalyzer][analyzer] and [SpeechTranscriber][volatile] · system SDK | [Apple's speech pipeline][wwdc] supports tentative and finalized results. The volatile API is available on macOS 26. No redistributable open model license assumed. | In a native availability branch, feed `AnalyzerInput` from microphone buffers. Qualify `Speech.SpeechTranscriber` to avoid the Tandem protocol name. Map ranges and finality to `SpeechEvent`. Use existing on-device recognition on older systems or fall back to typing. |
| [WhisperKit][wk] · [MIT][wk-l], [Core ML models][wkw] declared MIT | Argmax's Swift [`AudioStreamTranscriber`][wkstream] distinguishes confirmed and unconfirmed segments. | SwiftPM `SpeechTranscriber` adapter. Let one component own the microphone. Keep confirmed spans, replace the tentative suffix, publish revisions and tear down the stream on Stop. |
| [whisper.cpp][wcpp] · [MIT][wcpp-l], [converted weights][wcppw] declared MIT | Apple silicon, Metal and Core ML support. The [`whisper-stream` example][wstream] captures with SDL2 and re-transcribes windows. | Run the example as a comparison CLI with text output. For a product adapter, use the C API on mono Float32 PCM windows, merge timestamped segments and emit revision events. |
| [Kyutai Moshi][moshi] and [delayed streams][kyu] · [MIT][moshi-mit] / [MIT][kyu-mit] Python and [Apache-2.0][moshi-l] / [Apache-2.0][kyu-l] Rust | [Moshi MLX][moshiw] is a spoken dialogue model. [Kyutai STT MLX][kyuw] predicts delayed transcript tokens. Both cards declare CC BY 4.0. Mac MLX implementations documented. | Prefer a local Python MLX STT worker. Send framed PCM at the model's input rate and receive timestamped tokens in JSONL. An upstream Rust WebSocket server is an alternative. Keep generated dialogue out of the tool stream. |
| [LiveKit Agents][live] · [Apache-2.0][live-l] including [plugin metadata][liveplug] | The [turn detector][livew] estimates end of utterance from text. Its [model license §3][livelic] requires LiveKit Agents, restricts using outputs to improve other models and imposes redistribution conditions. | Exclude standalone inference. Only evaluate within an eligible Agents integration. A local Agents worker could take transcript history and return a turn-end probability. |
| [Silero VAD][silero] · [MIT][silero-l] and [FluidAudio][fluid] · [Apache-2.0][fluid-l] | Silero predicts speech activity. FluidAudio supplies a [macOS 14 Swift package][fluidpkg] with [streaming state and hysteresis][vad] and [MIT-declared Core ML weights][silw]. | Split the existing audio tap. Feed 16 kHz mono Float32 to `VadManager.processStreamingChunk`. Keep `VadStreamState` per session. Use speech start/end events to schedule a proposal, never as user approval. |

**Commit rule (inference).** Default to explicit submission. In an opt-in on-device mode, require repeated agreement on the entire normalized intent, including negation, target and arguments. Allow one early local `list_apps` read only through `AgentLoop` and the usual allowlist. Authorize speculative planning only for a trusted loopback model. Keep the result private and provisional until final intent agrees. Never send partial speech or the app list to a remote provider. All other actions wait for final intent and the usual policy, even ones currently exempt from approval such as opening an app or creating a note. On “list apps … actually, don't”, discard the result, clear the preview and suppress follow-up calls. A VAD boundary alone cannot settle intent.

## Novel combinations to test

1. **Cancel a plan when the sentence changes (inference).** Pair Silero's endpoint hint with the OpenSky-style exact parser. For “open TextEdit” prepare the allowed local action and preview its name. If the sentence grows to “open TextEdit and type…”, drop the whole match and replan. Do not execute the prefix. Test against corrections, dictation inside quoted text and deliberate pauses.
2. **Label only what AX cannot name (inference).** Match live AX rectangles to local OCR and v3 detector boxes. Ask SmolVLM to name only unmatched crops. Cache labels by window, scale and crop digest. Reuse a label as a hint, never an AX handle. Keep a small context border to distinguish identical toolbar icons.
3. **Pair a stable prefix with a choice of drafts (inference).** Preserve byte-stable rules, instructions and the permitted tool schemas. Put variable approved context later. Check the *rendered* prefix and [`cache_n` and `prompt_n`][server] because the template can move tools. Test history-only proposals, the 0.6B draft for 1.7B and the EAGLE-3 head separately. Select by validated dispatch time, including failed calls. Keep caches ephemeral and isolated by run. Use repeated synthetic runs only for cross-run warm-cache experiments.
4. **Wait for the first useful change (inference).** Arm an AX observer before dispatch and watch for a changed region on the same target. Whichever signal arrives first triggers a bounded readback. Cancel the other wait once the expected state is confirmed. A notification or pixel difference alone cannot establish success. Keep the normal timeout on a static screen.
5. **Prioritize the speaker over background vision (inference).** While a local draft is active, defer nonessential crop captioning. Preserve only the newest candidate and accumulated dirty area. Compare tail latency and missed changes with concurrent inference under the same memory pressure.

## License compatibility with Tandem's MIT distribution

These are engineering choices for packaging. Review the precise revision, model file, conversion, dependencies and notices before release.

| Disposition (inference) | Scope and basis |
| --- | --- |
| Eligible to link, adapt or vendor with notices | [MIT][mit] examples include AXSwift, KeySender, WhisperKit, llama.cpp, the Apple capture **sample** and the two OpenSky projects. Preserve copyright and permission notices. [BSD-2-Clause][bsd] ImageHash requires notices and disclaimers, including for binary distributions. [Apache-2.0][apache] code such as FluidAudio, OpenCV and UI-TARS can retain its own terms within an MIT project. Include the license, retain applicable notices and mark changed files. Keep upstream license files distinct. |
| Treat weights separately | [Qwen target][targetlic], [draft][draftlic], [AngelSlim][angel-l], [SmolVLM][smolw], [Moondream 2][moonw], [Florence-2][flor-l] and [OmniParser v3][icon-detect-v3] have permissive declarations for the named artifacts. Prefer pinned optional downloads with digests and attribution. A root code license does not establish rights to a checkpoint or its base models. |
| Attribution or extra terms | [CC BY 4.0][by] covers the cited Kyutai models and the OmniParser root grant. Credit the source, link the terms and identify modifications. Prefer separate artifacts. The Apple SDK is a platform dependency. FastVLM code has its [own notice][fast-l]. Treat the [Moondream 3 preview][moon3], [CogAgent][coglic] and [LiveKit model][livelic] as separately reviewed options, subject to their actual conditions. |
| Keep out of the MIT binary | For GPL or AGPL components, use only an independently usable, optional process after review, or omit them. This includes [diri][diri-l], [legacy Open Interpreter][oldoi], [original OmniParser detector][icon-detect] and [Cua's optional perception extension][ext]. The [GNU FAQ][gnu] considers both communication and coupling. Process separation does not automatically settle obligations. Review corresponding-source duties on distribution and [AGPL §13][agpl] for modified network-facing software. |
| Exclude from the product | [FastVLM weights][fast-lm] are limited to qualifying research. [CC BY-NC][nc] restricts commercial use. A sidecar or download does not remove such restrictions. Treat [missing grants][unknown], including Aguvis weight terms and any unverified ScreenAI artifacts, as unavailable for redistribution. Medusa and Lookahead are research comparisons here because hardware or matching heads remain unverified. |

## Phased build order and exit criteria (inference)

### Common control (inference)

Use the [README's exact `list_apps` command][readme] and fixed TextEdit/Safari question on the same Apple silicon MacBook Pro. Keep the local GGUF digest, alias, template, sampling settings, allowed tools, power mode and fixture app states fixed. Disable exact-command routing on this control so the model must generate `list_apps({})`. Keep both apps' true states available for an independent check. The [MacBook Pro recording][mbp] did not independently establish those states.

- **Baseline facts.** The [existing CLI][cli] and [saved trail][trail] have whole-second timestamps and no request-start event. They establish ordering only. The [parallel timing branch at `411cb21`][timing] documents `--timings` for streaming and `--no-stream --timings` for buffered mode, inserted before the goal. Those options are absent at `dd4f53b`.
- **Primary latency.** Read `first_tool_dispatch_ms` from the final `timings` event. It measures first request to validated call entering policy review, including fallback. Report `streamed` and `total_wall_ms` separately. Count nulls, incorrect tools, extra calls, timeouts and incorrect answers as failures. Check `call(list_apps) → result(ok) → optional call(done) → finished` and verify the two reported statuses. A matched local route has no model-dispatch sample. Time submission to executor entry separately.
- **Decision rule.** Start with repeated pairs of identical baseline runs to measure ordinary variation. Predeclare the sample count and noise band before comparing variants. Alternate baseline and candidate on the same machine. Report median and p95 by cold or warm state and actual stream mode. A **control pass** requires unchanged or better success, no unexpected actions or permission prompts, and no dispatch or total p95 regression outside that band. A **win** additionally improves the relevant median beyond the noise band on a repeat run. Compare cold launches separately from resident use. Never discard failed requests to claim a win.

| Phase | Change to isolate | Exit test |
| --- | --- | --- |
| 0 · Measure | Establish buffered and streamed baselines with the planned timing work. | Reproduce the correct `list_apps` trail and independent statuses. Establish separate baseline distributions, fallback counts and noise bands. Missing or null timing cannot establish a baseline. |
| 1 · Remove unnecessary turns | Add exact parsing for a small final-intent allowlist. Use the existing prefix and streaming work on misses. | `list_apps` model control passes. A separate exact “list running apps” fixture wins on submission-to-executor time and makes no model request. Negation and compound goals never trigger a prefix action. |
| 2 · Accelerate remaining turns | Feed the parallel server benchmark the prefix, n-gram, independent draft and EAGLE-3 variants. | Require a `list_apps` dispatch win versus the same warm non-speculative server and a control pass. Repeat with a varied goal suffix and a nonempty-argument fixture. Retain the baseline if nothing wins. |
| 3 · Overlap speech | Compare existing partials alone, partials with VAD and one optional local ASR adapter. | Typed `list_apps` control passes with audio active. Spoken replay of the same request wins on end-of-speech to correct result. Report onset to preview separately. Corrections, silence, revocation and Stop cause no stale disclosure or external action. |
| 4 · Filter vision | Attach the read-only region gate to planned capture. Compare AX alone, changed crops with OCR and a VLM fallback. | `list_apps` control passes while a separate authorized synthetic capture runs. The control emits no image. On a separate unlocked fixture, static frames skip vision, tiny edits are detected and change-to-correct-label wins over full-frame inference. Verify zero transfers after denial or Stop. |
| 5 · Shorten verified follow-up | After takeover works, try AX notifications with bounded readback. | `list_apps` control passes under combined load. A disposable TextEdit fixture wins on dispatch-to-confirmed-state without stale targets, stray input, false confirmations or reused approval. Exercise takeover during motion and a same-PID window switch. |

### Risks and open questions (inference)

- **Cache isolation.** Does the chosen server retain a previous prompt across runs? Verify eviction and reuse with synthetic data. Disable reuse where isolation cannot be demonstrated.
- **Shared memory.** Can the target, draft, ASR and projector coexist without slowing the p95? Track pressure and cancellations. Drop the draft or defer the VLM before increasing concurrency.
- **Wrong target.** Does hashing miss a single changed character, or does a caption confuse repeated icons? Force a fresh observation on focus, scale or generation changes. Abstain on disagreement.
- **Meaning of success.** Can a failed, interrupted or declined tool still produce a plausible answer? Count observed outcomes separately from dispatch and model completion. Log only durations, route, tool name, counts and status. Keep audio, prompts, UI text and images out of metrics.
- **Portability.** Exact Apple silicon speed, model conversions, end-to-end tool support on alternative servers, and the three posts' performance claims remain unverified. Gate each adapter independently and keep the existing local path available.

## Sources

Checked 14 December 2026. Each project links to its repository and its license evidence. Model and API links identify the artifacts and interfaces discussed above. Branch links track upstream changes.

### Tandem

- [Sdefendre/tandem][tandem] · [MIT][license] · [Package][pkg] · [CLI fixture][readme] · [Gap analysis][gap] · [Mac mini][mini] · [CLI trail][trail] · [MacBook Pro][mbp]
- [Contracts][contracts] · [AgentLoop][loop] · [ChatPlanner][chat] · [Tools][tools] · [ActionReview][review] · [MacExecutor][mac] · [Input][input] · [UITree][ax] · [Speech][speech]
- [AppModel][app] · [Panel][panel] · [Callout][callout] · [CLI][cli]
- [Skydive replication plan][plan] · [Parallel stream work][stream] · [CLI timing contract][timing]

### Planning and inference

- [ggml-org/llama.cpp][llama] · [License][llama-l] · [Server][server] · [Metal][metal] · [Speculation][spec] · [Vision][mtmd]
- [Qwen/Qwen3-1.7B][target] · [1.7B terms][targetlic] · [1.7B files][targettok] · [1.7B GGUF][targetgg] · [Qwen/Qwen3-0.6B][draft] · [0.6B terms][draftlic] · [0.6B files][drafttok] · [0.6B GGUF][draftgg]
- [SafeAILab/EAGLE][eagle] · [License][eagle-l] · [AngelSlim/Qwen3-1.7B_eagle3][angel] · [Head terms][angel-l]
- [FasterDecoding/Medusa][medusa] · [License][medusa-l]
- [hao-ai-lab/LookaheadDecoding][look] · [License][look-l]
- [ml-explore/mlx-lm][mlx] · [License][mlx-l] · [Server][mlxserver] · [Generation][mlxgen]
- [EricLBuehler/mistral.rs][mrs] · [License][mrs-l] · [Speculation][mrsspec]
- [ml-explore/mlx-swift][swift] · [License][swift-l]
- [ml-explore/mlx-swift-examples][examples] · [License][examples-l]
- [ml-explore/mlx-swift-lm][swiftlm] · [License][swiftlm-l] · [Package][swiftpkg] · [Speculation][swiftspec] · [SmolVLM2][swiftsmol]
- [lmstudio-ai/mlx-engine][lms] · [License][lms-l] · [Host API][lmsapi]
- [ollama/ollama][ollama] · [License][ollama-l] · [OpenAI API][ollapi] · [Metal][ollmetal]

### Capture and vision

- [Apple sample][sample] · [Sample ZIP with LICENSE.txt][sample-l] · [Dirty rectangles][dirty] · [Frame metadata][sckmeta] · [Vision OCR][ocr]
- [opencv/opencv][cv] · [License][cv-l]
- [opencv/opencv_contrib][phash] · [License][phash-l] · [pHash implementation][phash-c]
- [JohannesBuchner/imagehash][imagehash] · [License][imagehash-l]
- [apple-aiml-research/ml-fastvlm][fast] · [License][fast-l] · [Model terms][fast-lm] · [apple/FastVLM-0.5B][fastw]
- [huggingface/smollm][smol] · [License][smol-l] · [HuggingFaceTB/SmolVLM-256M-Instruct][smolw] · [ggml-org/SmolVLM-256M-Instruct-GGUF][smolgg]
- [m87-labs/moondream][moon] · [License][moon-l] · [vikhyatk/moondream2][moonw] · [v3 preview terms][moon3]
- [huggingface/transformers][tf] · [License][tf-l] · [Florence-2 implementation][florcode] · [microsoft/Florence-2-base][flor] · [Model terms][flor-l]
- [microsoft/OmniParser][omni] · [License][omni-l] · [Detector loader][omni-code] · [microsoft/OmniParser-v2.0][omniw] · [icon_detect][icon-detect] · [icon_detect_v3][icon-detect-v3] · [icon_caption][icon-caption]
- [MulongXie/UIED][uied] · [License][uied-l] · [Google ScreenAI][screenai]

### Agents and native interaction

- [OS-Copilot/OS-Atlas][atlas] · [License][atlas-l] · [OS-Copilot/OS-Atlas-Base-7B][atlasw]
- [xlang-ai/aguvis][agu] · [Package metadata][agupkg] · [CLI][agucli] · [xlangai/Aguvis-7B-720P][aguw]
- [showlab/ShowUI][show] · [License][show-l] · [showlab/ShowUI-2B][showw]
- [bytedance/UI-TARS][tars] · [License][tars-l] · [Coordinates][coords] · [ByteDance-Seed/UI-TARS-1.5-7B][tarsw]
- [bytedance/UI-TARS-desktop][desktop] · [License][desktop-l] · [Parser][tparser] · [Parser package][tpkg]
- [zai-org/CogAgent][cog] · [License][cog-l] · [zai-org/cogagent-9b-20241220][cogw] · [Model terms][coglic]
- [simular-ai/Agent-S][agents] · [License][agents-l] · [S2 grounding][aci]
- [trycua/cua][cua] · [License][cua-l] · [Driver][driver] · [Driver manifest][dlic] · [Perception extension][ext] · [Lume][lume]
- [openinterpreter/openinterpreter][oi] · [License][oi-l] · [Legacy license][oldoi] · [Legacy mouse][oldmouse]
- [browser-use/browser-use][browser] · [License][browser-l]
- [saadkamal/opensky][opensky] · [License][opensky-l] · [Local parser][command] · [Saad on X][post1]
- [StoicEnso/opensky-computer-use][sky] · [License][sky-l] · [AX budget][budget] · [Ihusan on X][post2]
- [cristicretu/diri][diri] · [License][diri-l] · [Driver manager][diricua] · [Cristi on X][post3]
- [openclaw/Peekaboo][peek] · [License][peek-l]
- [tmandry/AXSwift][axswift] · [License][axswift-l] · [Observer][observer]
- [jordanbaird/KeySender][key] · [License][key-l] · [Event posting][keysrc]
- [sindresorhus/KeyboardShortcuts][hotkey] · [License][hotkey-l]

### Voice

- [SpeechAnalyzer][analyzer] · [Volatile results][volatile] · [WWDC25 session][wwdc]
- [argmaxinc/argmax-oss-swift][wk] · [License][wk-l] · [Streaming actor][wkstream] · [argmaxinc/whisperkit-coreml][wkw]
- [ggml-org/whisper.cpp][wcpp] · [License][wcpp-l] · [Stream example][wstream] · [ggerganov/whisper.cpp][wcppw]
- [kyutai-labs/moshi][moshi] · [License][moshi-l] · [MIT terms][moshi-mit] · [kyutai/moshiko-mlx-bf16][moshiw]
- [kyutai-labs/delayed-streams-modeling][kyu] · [License][kyu-l] · [MIT terms][kyu-mit] · [kyutai/stt-1b-en_fr-mlx][kyuw]
- [livekit/agents][live] · [License][live-l] · [Plugin][liveplug] · [livekit/turn-detector][livew] · [Model terms][livelic]
- [snakers4/silero-vad][silero] · [License][silero-l]
- [FluidInference/FluidAudio][fluid] · [License][fluid-l] · [Package][fluidpkg] · [VAD guide][vad] · [FluidInference/silero-vad-coreml][silw]

### Distribution terms

- [MIT][mit] · [BSD-2-Clause][bsd] · [Apache-2.0][apache] · [CC BY 4.0][by] · [CC BY-NC 4.0][nc] · [GNU aggregation FAQ][gnu] · [AGPL §13][agpl] · [Missing license][unknown]

[tandem]: https://github.com/Sdefendre/tandem
[license]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/LICENSE
[pkg]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Package.swift
[readme]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/README.md
[gap]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/docs/design/skydive-gap-analysis.md
[mini]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/docs/evidence/2026-12-14-mac-mini/README.md
[trail]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/docs/evidence/2026-12-14-mac-mini/running-final.jsonl
[mbp]: https://github.com/Sdefendre/tandem/blob/b1cbd801c7eb8bb7fa7ca1cc3fe370d82369c6e5/docs/evidence/2026-12-14-macbook-pro/README.md
[contracts]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/Contracts.swift
[loop]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/AgentLoop.swift
[chat]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/ChatPlanner.swift
[tools]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/Tools.swift
[review]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/ActionReview.swift
[mac]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/MacExecutor.swift
[input]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/Input.swift
[ax]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/UITree.swift
[speech]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCore/Speech.swift
[app]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemApp/AppModel.swift
[panel]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemApp/Panel.swift
[callout]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemApp/Callout.swift
[cli]: https://github.com/Sdefendre/tandem/blob/dd4f53bbdee2a92669ca9c970be6b7edcd83d810/Sources/TandemCLI/CLI.swift
[plan]: https://github.com/Sdefendre/tandem/blob/fc8e4ff3abbf26df27ce357358132f50b66e7d9d/docs/research/skydive-replication-plan.md
[stream]: https://github.com/Sdefendre/tandem/blob/411cb219a2976056edb19c553c3dc6900136eb77/Sources/TandemCore/ChatStream.swift
[timing]: https://github.com/Sdefendre/tandem/blob/411cb219a2976056edb19c553c3dc6900136eb77/README.md
[llama]: https://github.com/ggml-org/llama.cpp
[llama-l]: https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/LICENSE
[server]: https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/tools/server/README.md
[metal]: https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/docs/build.md
[spec]: https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/docs/speculative.md
[mtmd]: https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/tools/mtmd/README.md
[target]: https://huggingface.co/Qwen/Qwen3-1.7B
[targetlic]: https://huggingface.co/Qwen/Qwen3-1.7B/blob/main/LICENSE
[targettok]: https://huggingface.co/api/models/Qwen/Qwen3-1.7B/tree/main
[targetgg]: https://huggingface.co/unsloth/Qwen3-1.7B-GGUF
[draft]: https://huggingface.co/Qwen/Qwen3-0.6B
[draftlic]: https://huggingface.co/Qwen/Qwen3-0.6B/blob/main/LICENSE
[drafttok]: https://huggingface.co/api/models/Qwen/Qwen3-0.6B/tree/main
[draftgg]: https://huggingface.co/unsloth/Qwen3-0.6B-GGUF
[eagle]: https://github.com/SafeAILab/EAGLE
[eagle-l]: https://github.com/SafeAILab/EAGLE/blob/main/LICENSE
[angel]: https://huggingface.co/AngelSlim/Qwen3-1.7B_eagle3
[angel-l]: https://huggingface.co/AngelSlim/Qwen3-1.7B_eagle3/blob/main/License_AngelSlim_model_and_dataset.txt
[medusa]: https://github.com/FasterDecoding/Medusa
[medusa-l]: https://github.com/FasterDecoding/Medusa/blob/main/LICENSE
[look]: https://github.com/hao-ai-lab/LookaheadDecoding
[look-l]: https://github.com/hao-ai-lab/LookaheadDecoding/blob/main/LICENSE
[mlx]: https://github.com/ml-explore/mlx-lm
[mlx-l]: https://github.com/ml-explore/mlx-lm/blob/main/LICENSE
[mlxserver]: https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/server.py
[mlxgen]: https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/generate.py
[mrs]: https://github.com/EricLBuehler/mistral.rs
[mrs-l]: https://github.com/EricLBuehler/mistral.rs/blob/master/LICENSE
[mrsspec]: https://github.com/EricLBuehler/mistral.rs/blob/master/docs/src/content/docs/guides/perf/speculative-decoding.mdx
[swift]: https://github.com/ml-explore/mlx-swift
[swift-l]: https://github.com/ml-explore/mlx-swift/blob/main/LICENSE
[examples]: https://github.com/ml-explore/mlx-swift-examples
[examples-l]: https://github.com/ml-explore/mlx-swift-examples/blob/main/LICENSE
[swiftlm]: https://github.com/ml-explore/mlx-swift-lm
[swiftlm-l]: https://github.com/ml-explore/mlx-swift-lm/blob/main/LICENSE
[swiftpkg]: https://github.com/ml-explore/mlx-swift-lm/blob/main/Package.swift
[swiftspec]: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/SpeculativeDecoding.swift
[swiftsmol]: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXVLM/Models/SmolVLM2.swift
[lms]: https://github.com/lmstudio-ai/mlx-engine
[lms-l]: https://github.com/lmstudio-ai/mlx-engine/blob/main/LICENSE
[lmsapi]: https://lmstudio.ai/docs/developer/openai-compat
[ollama]: https://github.com/ollama/ollama
[ollama-l]: https://github.com/ollama/ollama/blob/main/LICENSE
[ollapi]: https://docs.ollama.com/api/openai-compatibility
[ollmetal]: https://docs.ollama.com/gpu
[sample]: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos
[sample-l]: https://docs-assets.developer.apple.com/published/9db8b3fae777/CapturingScreenContentInMacOS.zip
[dirty]: https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo/dirtyrects
[sckmeta]: https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo
[ocr]: https://developer.apple.com/documentation/vision/vnrecognizetextrequest
[cv]: https://github.com/opencv/opencv
[cv-l]: https://github.com/opencv/opencv/blob/4.x/LICENSE
[phash]: https://github.com/opencv/opencv_contrib
[phash-l]: https://github.com/opencv/opencv_contrib/blob/4.x/LICENSE
[phash-c]: https://github.com/opencv/opencv_contrib/blob/4.x/modules/img_hash/src/phash.cpp
[imagehash]: https://github.com/JohannesBuchner/imagehash
[imagehash-l]: https://github.com/JohannesBuchner/imagehash/blob/master/LICENSE
[fast]: https://github.com/apple-aiml-research/ml-fastvlm
[fast-l]: https://github.com/apple-aiml-research/ml-fastvlm/blob/main/LICENSE
[fast-lm]: https://github.com/apple-aiml-research/ml-fastvlm/blob/main/LICENSE_MODEL
[fastw]: https://huggingface.co/apple/FastVLM-0.5B
[smol]: https://github.com/huggingface/smollm
[smol-l]: https://github.com/huggingface/smollm/blob/main/LICENSE
[smolw]: https://huggingface.co/HuggingFaceTB/SmolVLM-256M-Instruct
[smolgg]: https://huggingface.co/ggml-org/SmolVLM-256M-Instruct-GGUF
[moon]: https://github.com/m87-labs/moondream
[moon-l]: https://github.com/m87-labs/moondream/blob/main/LICENSE
[moonw]: https://huggingface.co/vikhyatk/moondream2
[moon3]: https://huggingface.co/moondream/moondream3-preview/blob/main/LICENSE.md
[tf]: https://github.com/huggingface/transformers
[tf-l]: https://github.com/huggingface/transformers/blob/main/LICENSE
[florcode]: https://github.com/huggingface/transformers/blob/main/src/transformers/models/florence2/modeling_florence2.py
[flor]: https://huggingface.co/microsoft/Florence-2-base
[flor-l]: https://huggingface.co/microsoft/Florence-2-base/blob/main/LICENSE
[omni]: https://github.com/microsoft/OmniParser
[omni-l]: https://github.com/microsoft/OmniParser/blob/master/LICENSE
[omni-code]: https://github.com/microsoft/OmniParser/blob/master/util/utils.py
[omniw]: https://huggingface.co/microsoft/OmniParser-v2.0
[icon-detect]: https://huggingface.co/microsoft/OmniParser-v2.0/blob/main/icon_detect/LICENSE
[icon-detect-v3]: https://huggingface.co/microsoft/OmniParser-v2.0/blob/main/icon_detect_v3/LICENSE
[icon-caption]: https://huggingface.co/microsoft/OmniParser-v2.0/blob/main/icon_caption/LICENSE
[uied]: https://github.com/MulongXie/UIED
[uied-l]: https://github.com/MulongXie/UIED/blob/master/LICENSE
[screenai]: https://research.google/blog/screenai-a-visual-language-model-for-ui-and-visually-situated-language-understanding/
[atlas]: https://github.com/OS-Copilot/OS-Atlas
[atlas-l]: https://github.com/OS-Copilot/OS-Atlas/blob/main/LICENSE
[atlasw]: https://huggingface.co/OS-Copilot/OS-Atlas-Base-7B
[agu]: https://github.com/xlang-ai/aguvis
[agupkg]: https://github.com/xlang-ai/aguvis/blob/main/pyproject.toml
[agucli]: https://github.com/xlang-ai/aguvis/blob/main/src/aguvis/serve/cli.py
[aguw]: https://huggingface.co/xlangai/Aguvis-7B-720P
[show]: https://github.com/showlab/ShowUI
[show-l]: https://github.com/showlab/ShowUI/blob/main/LICENSE
[showw]: https://huggingface.co/showlab/ShowUI-2B
[tars]: https://github.com/bytedance/UI-TARS
[tars-l]: https://github.com/bytedance/UI-TARS/blob/main/LICENSE
[coords]: https://github.com/bytedance/UI-TARS/blob/main/README_coordinates.md
[tarsw]: https://huggingface.co/ByteDance-Seed/UI-TARS-1.5-7B
[desktop]: https://github.com/bytedance/UI-TARS-desktop
[desktop-l]: https://github.com/bytedance/UI-TARS-desktop/blob/main/LICENSE
[tparser]: https://github.com/bytedance/UI-TARS-desktop/blob/main/multimodal/gui-agent/action-parser/src/actionParser.ts
[tpkg]: https://github.com/bytedance/UI-TARS-desktop/blob/main/multimodal/gui-agent/action-parser/package.json
[cog]: https://github.com/zai-org/CogAgent
[cog-l]: https://github.com/zai-org/CogAgent/blob/main/LICENSE
[cogw]: https://huggingface.co/zai-org/cogagent-9b-20241220
[coglic]: https://huggingface.co/zai-org/cogagent-9b-20241220/blob/main/LICENSE
[agents]: https://github.com/simular-ai/Agent-S
[agents-l]: https://github.com/simular-ai/Agent-S/blob/main/LICENSE
[aci]: https://github.com/simular-ai/Agent-S/blob/main/gui_agents/s2/agents/grounding.py
[cua]: https://github.com/trycua/cua
[cua-l]: https://github.com/trycua/cua/blob/main/LICENSE.md
[driver]: https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md
[dlic]: https://github.com/trycua/cua/blob/main/libs/cua-driver/rust/Cargo.toml
[ext]: https://github.com/trycua/cua/blob/main/libs/cua-driver/docs/perception-extension.md
[lume]: https://github.com/trycua/cua/blob/main/libs/lume/README.md
[oi]: https://github.com/openinterpreter/openinterpreter
[oi-l]: https://github.com/openinterpreter/openinterpreter/blob/main/LICENSE
[oldoi]: https://github.com/openinterpreter/openinterpreter/blob/v0.4.2/LICENSE
[oldmouse]: https://github.com/openinterpreter/openinterpreter/blob/v0.4.2/interpreter/core/computer/mouse/mouse.py
[browser]: https://github.com/browser-use/browser-use
[browser-l]: https://github.com/browser-use/browser-use/blob/main/LICENSE
[opensky]: https://github.com/saadkamal/opensky
[opensky-l]: https://github.com/saadkamal/opensky/blob/main/LICENSE
[command]: https://github.com/saadkamal/opensky/blob/main/app/commands.js
[post1]: https://x.com/saadkamal/status/2132620847311716805
[sky]: https://github.com/StoicEnso/opensky-computer-use
[sky-l]: https://github.com/StoicEnso/opensky-computer-use/blob/main/LICENSE
[budget]: https://github.com/StoicEnso/opensky-computer-use/blob/main/Native/Sources/OpenSkyDaemon/AXObservationBudget.swift
[post2]: https://x.com/ihusanadam00/status/2132524574159843488
[diri]: https://github.com/cristicretu/diri
[diri-l]: https://github.com/cristicretu/diri/blob/main/LICENSE
[diricua]: https://github.com/cristicretu/diri/blob/main/diri-odin/src/computer_use.odin
[post3]: https://x.com/cristicrtu/status/2132514689686884686
[peek]: https://github.com/openclaw/Peekaboo
[peek-l]: https://github.com/openclaw/Peekaboo/blob/main/LICENSE
[axswift]: https://github.com/tmandry/AXSwift
[axswift-l]: https://github.com/tmandry/AXSwift/blob/main/LICENSE
[observer]: https://github.com/tmandry/AXSwift/blob/main/Sources/Observer.swift
[key]: https://github.com/jordanbaird/KeySender
[key-l]: https://github.com/jordanbaird/KeySender/blob/main/LICENSE
[keysrc]: https://github.com/jordanbaird/KeySender/blob/main/Sources/KeySender/KeySender.swift
[hotkey]: https://github.com/sindresorhus/KeyboardShortcuts
[hotkey-l]: https://github.com/sindresorhus/KeyboardShortcuts/blob/main/license
[analyzer]: https://developer.apple.com/documentation/speech/speechanalyzer
[volatile]: https://developer.apple.com/documentation/speech/speechtranscriber/reportingoption/volatileresults
[wwdc]: https://developer.apple.com/videos/play/wwdc2025/277/
[wk]: https://github.com/argmaxinc/argmax-oss-swift
[wk-l]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/LICENSE
[wkstream]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Audio/AudioStreamTranscriber.swift
[wkw]: https://huggingface.co/argmaxinc/whisperkit-coreml
[wcpp]: https://github.com/ggml-org/whisper.cpp
[wcpp-l]: https://github.com/ggml-org/whisper.cpp/blob/master/LICENSE
[wstream]: https://github.com/ggml-org/whisper.cpp/blob/master/examples/stream/README.md
[wcppw]: https://huggingface.co/ggerganov/whisper.cpp
[moshi]: https://github.com/kyutai-labs/moshi
[moshi-l]: https://github.com/kyutai-labs/moshi/blob/main/LICENSE-APACHE
[moshi-mit]: https://github.com/kyutai-labs/moshi/blob/main/LICENSE-MIT
[moshiw]: https://huggingface.co/kyutai/moshiko-mlx-bf16
[kyu]: https://github.com/kyutai-labs/delayed-streams-modeling
[kyu-l]: https://github.com/kyutai-labs/delayed-streams-modeling/blob/main/LICENSE-APACHE
[kyu-mit]: https://github.com/kyutai-labs/delayed-streams-modeling/blob/main/LICENSE-MIT
[kyuw]: https://huggingface.co/kyutai/stt-1b-en_fr-mlx
[live]: https://github.com/livekit/agents
[live-l]: https://github.com/livekit/agents/blob/main/LICENSE
[liveplug]: https://github.com/livekit/agents/blob/main/livekit-plugins/livekit-plugins-turn-detector/pyproject.toml
[livew]: https://huggingface.co/livekit/turn-detector
[livelic]: https://huggingface.co/livekit/turn-detector/blob/main/LICENSE
[silero]: https://github.com/snakers4/silero-vad
[silero-l]: https://github.com/snakers4/silero-vad/blob/master/LICENSE
[fluid]: https://github.com/FluidInference/FluidAudio
[fluid-l]: https://github.com/FluidInference/FluidAudio/blob/main/LICENSE
[fluidpkg]: https://github.com/FluidInference/FluidAudio/blob/main/Package.swift
[vad]: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/VAD/GettingStarted.md
[silw]: https://huggingface.co/FluidInference/silero-vad-coreml
[mit]: https://opensource.org/license/mit
[bsd]: https://opensource.org/license/bsd-2-clause
[apache]: https://www.apache.org/licenses/LICENSE-2.0
[by]: https://creativecommons.org/licenses/by/4.0/
[nc]: https://creativecommons.org/licenses/by-nc/4.0/
[gnu]: https://www.gnu.org/licenses/gpl-faq.html#MereAggregation
[agpl]: https://www.gnu.org/licenses/agpl-3.0.en.html#section13
[unknown]: https://choosealicense.com/no-permission/
