# Read the screen while the user is still speaking

**Status:** plan only, 16 December 2026. No code in this change.

## Goal

On `main`, dictation fills an editable draft that the user must submit (`AppModel.toggleListening` and `submit` in `Sources/TandemApp/AppModel.swift`). #10 adds `runAfterSpeaking` (default on), which submits after a pause. In both cases Tandem looks at the screen only after a run starts and the user approves an inspection. The [gap analysis](skydive-gap-analysis.md) marks **Acting during speech** and **Follow-up instructions** as missing. It ranks live perception with a microphone (item 9) at 5 × 2 = 10. The [replication plan](../research/skydive-replication-plan.md) (§3, ranked row 5) proposes provisional transcripts feeding a cancellable planner, with effects held until intent is final.

This doc narrows that to one goal: **do local, read-only preparation while the user speaks, so the first action can start sooner after they stop.** Acting still waits for submitted intent and normal approval.

An X post by @milindlabs (16 December 2026) argues that perception, reasoning, speech and execution should run concurrently. That is opinion, not evidence. This plan adopts only the local, read-only parts.

## Start conditions

Work starts only when the **mandatory prerequisites** have landed on `main`, and the plan is revised against what actually merged:

**Mandatory (all stages):**
- **#10** (`codex/tandem-desktop-integration`, draft). It adds `SpeechEndpoint` (`Sources/TandemCore/SpeechEndpoint.swift`), which ends a turn after about 0.7 s of microphone quiet once a transcript exists. It also adds `runAfterSpeaking`, plus `LiveObservation`, `LiveFrame`/`FrameOutput` and `FrameSelector` (`Sources/TandemCore/`). This plan depends on **#10's copies** of the capture files. #7 is still open, and its versions differ. `AppleSpeechTranscriber` already sets `shouldReportPartialResults = true` on `main` (`Sources/TandemCore/Speech.swift`).
- **#11** (`feat/mid-run-voice-corrections`, stacked on #10). It adds the `Corrections` queue (`Sources/TandemCore/Corrections.swift`), which is folded in at step boundaries through `Planner.correct(_:)`. It also adds on-device-only correction speech.

**Additional prerequisites for Stage 3:**
- **#12** (`feat/secret-redaction`). It adds `SecretRedactor` for request text and still screenshots.
- **Post-action "what changed" checks** (`feat/what-changed-checks`, open branch on `origin`). Adds bounded local `UIDiff` window comparisons after acting.

If #10 or #11 closes unmerged, this doc is rewritten. If #12 or `feat/what-changed-checks` does not land, Stage 3 is dropped; Stages 0–2 can still be implemented and measured behind a default-off flag.

## Baseline numbers

From #10's [`docs/research/desktop-check-2026-12-16.md`](https://github.com/Sdefendre/tandem/blob/8fb69b3f9fd85952350ddab6eed585243d9b40a8/docs/research/desktop-check-2026-12-16.md) (pinned to `8fb69b3`; switch to a relative path after #10 merges):

- **714 ms**: `SpeechEndpoint` detected the end of generated `say` audio in a test that simulates a transcript.
- **207 ms**: Calculator was verified in front, measured from an injected final transcript. That path uses `LocalLaunchRouter`, not provider planning.

### Measured baseline (16 December 2026)

**This is a local measurement, not end-to-end speech-to-action.** Owner's run on a MacBook Pro (M4 Pro, macOS 27.3).

- **Method:** the release CLI was built from `main` at `cecefc2` in a clean worktree. The model was Qwen3-1.7B-Q4_K_M on llama-server at 127.0.0.1 with the README settings, behind a loopback timing proxy that logged each chat request. A pty driver timestamped the JSONL events. There were 5 runs per task, with tools restricted per task. The driver answered the `open_url` approval, and that time (about 0.30 s) is excluded.
- **Goal submitted → first action completed** (median / p95 of 5):

  | Task | Tool | Median | p95 | OK |
  | --- | --- | --- | --- | --- |
  | Show Downloads | `open_folder` | 354 ms | 461 ms | 5/5 |
  | Open example.org in Safari | `open_url` | 448 ms | 567 ms | 5/5 |
  | "Open TextEdit." | `open_app` | 352 ms | 440 ms | 5/5 |

  With the goal "Open TextEdit and report whether it is in front.", the model returned `open_app` and `done` together on the first turn, and Tandem rejected it. That task went 0/5 (10 runs across two instruction variants).
- **Per step (median):** the first planner request took 164–232 ms (prompt about 410 tokens, mostly cached). Action execution took 151–190 ms and the final `done` request 180–276 ms. Whole runs took 535–732 ms.
- **`SpeechEndpoint`** (#10 at `8fb69b3`, synthesized `say` fixtures for the three task phrases): it fired 0.659 s, 0.689 s and 0.680 s after the last audible block.
- **Not measured:** Apple Speech's final-result latency on a live microphone, because the test process has no Speech Recognition grant. So speech end → first action is at least the endpoint delay (about 0.66–0.69 s), plus recognition finalization (unmeasured), plus about 0.35–0.45 s.

No end-to-end live-microphone measurement is documented. **Inference:** the endpoint delay and recognition finalization are the larger, less-known costs. The planner prompt is already mostly cached. So prompt prefill (Stage 3) has the least room to help.

## Rules for every stage

Before **submitted intent** and normal approval, Tandem may only do work that stays on the Mac and changes nothing.

- **No side effects.** No clicks, keys, AX writes, launches, scripts or file writes. No speculative clicks.
- **Nothing leaves the Mac before submit.** There are no exceptions and no per-provider opt-in: no first-utterance traffic leaves before the run is submitted, and #10's `Contracts.swift` already rejects remote live vision. During an already-submitted active run, Stage 3's gated prefill is strictly limited to already-approved redacted text from that run sent to a loopback provider (never partial transcripts, unapproved context, or images).
- **What counts as intent.** An automatic start uses only a final transcript (`runAfterSpeaking`, or a correction ending on a pause in #11). An explicit user submit (Return or the arrow) of the visible text also counts, even if that text is still a partial. #10 and #11's `AppModel` allow this. Tandem never starts a run on a partial by itself.
- **One teardown for every abandoned listening session.** Each listening session gets a session ID and a **generation** counter. The counter increments whenever warmed state is invalidated. Any warmed state, capture callback, or late result tagged with an older session or generation is discarded. The listening-session teardown in `AppModel` owns the cleanup, not `stop()`, because `stop()` requires an active run. It fires on:
  - saying "cancel" or "never mind"
  - switching to typing
  - clicking Stop while idle (calls `stopListening()` when no run is active)
  - session reset (`resetSession()`)
  - hiding the panel or pressing the start shortcut
  - Escape
  - a recognition error, the 3 s final-result timeout, or Screen Recording / Accessibility permission revocation
  - the final transcript becoming a draft with `runAfterSpeaking` off

  During a run, Stop, double Escape, takeover, and Revise also reach it through #11's discard path. In addition, because #11's `runEnded()` leaves a spoken correction open as a follow-up draft when a run completes naturally, natural run completion must explicitly cancel any run-bound prefill and hide obsolete `Callout` highlights (leaving only follow-up drafting, never run-bound speculative state).
- **What a new partial clears.** A partial that changes the verb or target clears **candidates** (Stage 2) and hides any active Stage 2 `Callout` highlight. Window snapshots are cleared only by the staleness rules below.

## Stages

### Stage 0: measure end to end

- **Records:** timestamps for the last voiced audio block (from `SpeechEndpoint`'s level check), endpoint fired, final result, submit (automatic or explicit), first planner request start and end, approval shown and resolved, and first action dispatched and completed. Uses `ContinuousClock` in a new `Sources/TandemCore/RunMetrics.swift` (gap-analysis item 4). Stores durations and tool names only.
- **Metric:** last voiced audio → first action completed, minus approval wait. Report median and p95.
- **Files:** `Speech.swift`, `SpeechEndpoint.swift`, `AgentLoop.swift`, `Sources/TandemApp/AppModel.swift`.
- **Test:** an injected transcriber and a fake clock check event order. **Fixtures:** keep local-router fixtures (`LocalLaunchRouter` on #10 handles both `"Open Calculator."` and `"Open TextEdit."` locally without provider planning, even though `"Open TextEdit."` used the planner on `main` in the baseline above) separate from provider-planned fixtures (`Show Downloads`, `Open example.org in Safari`, and a replacement non-router task such as a multi-step window action). One run uses a live microphone on a Mac with the Speech grant, to cover recognition finalization.

### Stage 1: warm the screen locally on the first partial

- **New behavior:** today the window read happens only after the user approves `getUITree` (`AgentLoop` → `MacExecutor` → `AXReader.snapshot`). Live capture starts only after a successful inspection (#10 `docs/live-vision.md`). This stage moves a **local** AX read of the frontmost window to the first partial, under a default-off setting. If live vision is also on, it adds a new capture-start path, so that `FrameOutput` holds a frame. Starting capture shows macOS's screen-recording indicator. The panel shows a "reading screen locally" state next to the microphone.
- **Not allowed:** sending the tree or frame anywhere. Warmed data is not an approval. The run must still ask for and get approval before anything is sent.
- **Staleness:** a snapshot is bound to session, generation, PID and window, and has a short maximum age (value set from Stage 1 data). A window switch, PID change, age expiry, or material frame change discards it. **Revalidate immediately before reuse or transmission** (not only at submit, because same-window content can also change during the approval wait): re-read or re-check the AX tree right before reusing or sending it, which covers same-window content changes with live vision off. If content changed, invalidate dependent candidates and any pending approval. A draft submitted later always gets a fresh read.
- **Files:** `Sources/TandemApp/AppModel.swift`, `UITree.swift`, `LiveObservation.swift`, `LiveFrame.swift`, and a new `Sources/TandemCore/SpeechPrefetch.swift`.
- **Test and measure:** with fake transcriber and capture sources, zero provider requests are made before submit. Each teardown trigger clears buffers and stops capture. Late capture callbacks are dropped. Replacing a same-window text field's content (before submit or during the approval wait) forces a re-read and invalidates dependent candidates and any pending approval. Measure the Stage 0 metric and **wasted prefetch**: snapshots discarded unused.

### Stage 2: pre-resolve candidate targets from stable partials

- **During speech:** when consecutive partials agree on verb and object ("open … Calculator", "click … Save"), match the object locally against the warmed snapshot and running apps. The result is a ranked candidate list that never leaves the Mac. **Inference (to measure):** this may shorten the target check after submit, while `LocalLaunchRouter` handles narrow launch requests locally.
- **Highlight:** a `Callout` marker is allowed only **during an active run** (a #11 correction), on an element from an observation approved earlier in that run. On the first utterance there is no such approval, so there is no highlight. **Inference:** this is how Jarhead's 120 ms prefire window (replication plan §3) could map to Tandem. That window isn't measured here.
- **Not allowed:** dispatching. The planner still chooses the action from submitted intent, against a fresh target check.
- **Files:** `SpeechPrefetch.swift`, `LocalLaunchRouter.swift`, `Sources/TandemApp/Callout.swift`, `MacExecutor.swift`.
- **Test and measure:** replay partial sequences with corrections (Save → Save As), pauses and a target that vanishes. Count **wrong commits** (an action target that differs from the submitted intent's target). Any wrong commit blocks the stage. Also report the Stage 0 metric and wasted prefetch.

### Stage 3 (gated experiment): prefill during a correction

Stage 3 runs only if Stage 0 shows the first planner request is a meaningful share of the metric. The baseline above suggests it may not be.

- **Scope:** only for a correction spoken during an active run, with a loopback provider, using redacted **text** from observations already approved in that run. No images until live-frame masking exists. There is no first-utterance prefill, because no approval exists yet. No partial transcripts are sent.
- **Prompt layout (to verify against #11's `ChatPlanner`):** #11's `ChatPlanner.correct(_:)` already appends corrections after prior tool observations (`system` → history → goal → tool calls/results → correction). Under prefix-only KV caching, llama-server reuses the longest matching prefix (some server configurations also support chunk reuse). Verify actual prefix/cache reuse (`cache_n`) against #11's existing message order before considering any reordering; if reordering is ever needed, it requires its own review.
- **Cache safety:** enable only after showing that the cache is isolated per run and not persisted (no slot save path). The replication plan's row 3 lists these requirements. Cancel in-flight prefill on teardown, staleness, or natural run completion (`runEnded()`).
- **Files:** `ChatPlanner.swift`, `AgentLoop.swift`, `SpeechPrefetch.swift`.
- **Test and measure:** a loopback fake provider checks request order and confirms no transcript, no image and nothing before approval or after teardown. Report the metric with and without prefill, `cache_n` and wasted prefill requests.

## Privacy and safety

- **Local-only audio.** Use on-device Apple Speech only (`requiresOnDevice: true`, as #11 does). If on-device recognition is unavailable, these stages stay off.
- **Redaction gap and `#10`/`#12` merge seam.** #12 masks request text in `ChatPlanner.body()` and still screenshots in `Input.capture`, skipping JPEG data URLs as already redacted. However, #10 builds every planner request in `ChatPlanner.requestBody(liveImage:)` and sends it through `ChatTransport.send(_:)` (with live frames encoded separately in `LiveFrame.swift`), rather than `body()`. **Two requirements follow:** (1) the `#10`/`#12` merge must route every request path—live-image requests and any Stage 3 prefill via `ChatTransport` included—through a single `SecretRedactor` text-redaction chokepoint, verified by tests on every path; and (2) **live frames remain unmasked** until an integration task adds redaction to that path and verifies it. Until then, no stage sends or prefills a live frame.
- **Approval per image and tree** is unchanged. Warming moves local reads earlier. It never moves approvals earlier.
- **Staleness.** Use the binding, age limit, and immediate pre-reuse / pre-transmission revalidation (invalidating dependent candidates and approvals on change) described in Stage 1. After acting, `feat/what-changed-checks` (`UIDiff`) reports observed local UI differences (or notes when a comparison is unavailable, such as an app or window switch); it provides post-action diagnostics rather than establishing intended task success.
- **No speculative clicks.** Highlights are local, click-through and drawn only on elements approved in the current run.
- **Visible state.** The panel shows listening and local screen reading. Stop stays visible during dictation (replication plan §3).

## Non-goals

- Wake word or always-on listening.
- Cloud audio streaming or audio sent to a model.
- Remote disclosure before submit, or batched approvals.
- Continuous full-desktop video. Capture stays window-scoped.

## Open questions

1. When is a partial "stable"? N agreeing revisions, a time window, or both? This needs real speech, not `say` fixtures.
2. Should warming start on the first partial or on raw voice onset? Wasted prefetch decides.
3. What maximum snapshot age balances reuse against staleness?
4. Should there ever be an approval UI during speech, for first-utterance context? This plan says no, for now.
5. How do corrections behave while Tandem's own actions are changing the screen?
