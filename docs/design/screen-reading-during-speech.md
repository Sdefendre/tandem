# Read the screen while the user is still speaking

**Status:** plan only, 16 December 2026. No code in this change.

## Goal

Today Tandem waits until speech ends, submits the transcript and only then looks at the screen. The [gap analysis](skydive-gap-analysis.md) marks **Acting during speech** and **Follow-up instructions** as missing. It ranks live perception with a microphone (item 9) at 5 × 2 = 10. The [replication plan](../research/skydive-replication-plan.md) (§3, ranked row 5, "Live partial speech") proposes streaming provisional transcripts to a cancellable planner while withholding effects until intent is final.

This doc narrows that to one goal: **do the read-only work of perception during speech, so the first action can start sooner after speech ends.** Tandem still waits for the final transcript and normal approval before acting.

An X post by @milindlabs (16 December 2026) argues that perception, reasoning, speech and execution must run concurrently: listen at once, read the screen during speech, predict intent, verify the target, act, observe and allow interruption. That is opinion, not evidence. This plan adopts only the read-only parts.

## Sequencing and assumptions

This work starts **after #10 and #11 are settled (merged or closed)**. It builds on their types as they land, and is revised if they change.

- **#10** (`codex/tandem-desktop-integration`, draft) adds `SpeechEndpoint` (`Sources/TandemCore/SpeechEndpoint.swift`). It ends a turn after 0.7 s of microphone quiet once a transcript exists. `AppleSpeechTranscriber` already sets `shouldReportPartialResults = true` on `main` (`Sources/TandemCore/Speech.swift`). #10 feeds its audio into `SpeechEndpoint` and adds window capture through `LiveObservation` and `FrameSelector` (`LiveObservation.swift`, `FrameSelection.swift`, from #7).
- **#11** (`feat/mid-run-voice-corrections`, stacked on #10) adds the `Corrections` queue (`Sources/TandemCore/Corrections.swift`). `AgentLoop` folds the queue into the planner at step boundaries through `Planner.correct(_:)`. Stop, double Escape, takeover and Revise discard the queue.
- **#12** (`feat/secret-redaction`) adds `SecretRedactor`. It redacts in `ChatPlanner.body()` and blacks out secrets in screenshots. This plan assumes #12 is merged.
- **Post-action "what changed" checks** (`feat/what-changed-checks`, in progress, not yet pushed at the time of writing). Assumed merged, so a fast first action is still followed by an observed result.

If #10 or #11 closes unmerged, this doc must be rewritten against whatever replaces them.

## Baseline numbers already in the repo

These come from [`docs/research/desktop-check-2026-12-16.md`](https://github.com/Sdefendre/tandem/blob/codex/tandem-desktop-integration/docs/research/desktop-check-2026-12-16.md) on #10:

- **714 ms**: `SpeechEndpoint` detected the end of generated `say` audio in an opt-in test that simulates a transcript.
- **207 ms**: Calculator was verified in front, measured from an injected final transcript.

Neither number covers a live user speaking into a microphone. Speech end to first action has never been measured end to end. Stage 0 adds that measurement.

## Hard rule for every stage

Before the final transcript and normal approval, Tandem may only do work that stays on the Mac and changes nothing.

- **No side effects.** No clicks, keys, AX value writes, app launches, scripts or file writes. No speculative clicks, even on a "likely" target.
- **Nothing leaves the Mac unapproved.** Tandem may read an AX tree or live frame locally. Sending it to any provider, including a loopback one, still needs the existing per-tree or per-image approval (`Policy.reason` in `Sources/TandemCore/Contracts.swift`). Approving a tree or image during speech does not approve any later action.
- **Partial transcripts never become goals.** Only the final transcript (or a typed submit) starts a run. #11 already applies this rule to corrections.
- **Everything is cancellable.** A new partial that changes the verb or target, a correction, barge-in, Stop, double Escape, takeover or Revise drops all warmed state in the same generation. The cancel path from #11 is extended to cover it.

## Stages

### Stage 0: measure first

- **During speech:** nothing new. Tandem records timestamps for speech onset, `SpeechEndpoint` firing, final transcript, first planner request, approval shown and first action dispatched.
- **Not allowed:** any new behavior. This stage only measures.
- **Files likely touched:** `Speech.swift`, `App/AppModel.swift`, `AgentLoop.swift`. Add `RunMetrics.swift` (gap-analysis item 4). Use `ContinuousClock`. Store durations and tool names only.
- **Test and measure:** a unit test with an injected transcriber and a fake clock checks event order. On one unlocked Mac, run repeated spoken Calculator, Finder and TextEdit tasks (the fixtures from #10). Report median and p95 for **speech end to first action**, with human approval wait reported separately. This becomes the baseline for Stages 1 to 3.

### Stage 1: warm the screen on speech onset

- **During speech:** on the first partial transcript, take a local `AXReader.snapshot` of the frontmost window (`UITree.swift`). If live vision is on, start `LiveObservation` on that window so `FrameSelector` already holds a fresh frame when speech ends. Both stay in memory. A window switch, PID change or material frame change (`FrameSelector`) marks the snapshot stale. A stale snapshot is retaken or dropped, never reused.
- **Not allowed:** sending the tree or frame anywhere. These are the same reads Tandem already does after submit. Only the timing changes.
- **Cancel:** Stop, barge-in, takeover or Revise stops capture and clears buffers, as `LiveObservation` already does on Stop.
- **Files likely touched:** `App/AppModel.swift` (onset hook), `UITree.swift`, `LiveObservation.swift`, a new `SpeechPrefetch.swift` holding the warmed state per session ID and generation.
- **Test and measure:** with a fake transcriber and fake capture source, assert that zero provider requests are made before the final transcript, and that Stop clears the buffers. Measure the Stage 0 metric again. Also count **wasted prefetch**: snapshots taken but discarded because they went stale or were cancelled.

### Stage 2: pre-resolve candidate targets from stable partials

- **During speech:** when consecutive partials agree on a verb and object (e.g. "open … Calculator", "click … Save"), match the object against the warmed AX snapshot and the running apps. The matcher runs locally and the result is a ranked candidate list. It may highlight a candidate with the existing `Callout` marker only if that element came from an already-approved observation, as in the replication plan's §3 Save / Save As example. This is an inference about how Jarhead's 120 ms prefire window could map to Tandem. That window is not measured here.
- **Not allowed:** dispatching anything. The planner still chooses the action from the final transcript. The candidates are a hint, and the action is checked against a fresh target before dispatch.
- **Cancel:** a partial that changes the verb or object clears the candidates and the marker. So does a correction (Save → Save As) or any stop path.
- **Files likely touched:** `SpeechPrefetch.swift`, `LocalLaunchRouter.swift` (#10 already routes launch requests narrowly and locally), `App/Callout.swift`, `MacExecutor.swift`.
- **Test and measure:** replay scripted partial sequences, including corrections, pauses and a target that vanishes mid-speech. Count **wrong commits**: actions whose target differs from the final-intent target. The target is zero, and any nonzero count blocks the stage. Report the Stage 0 metric and wasted prefetch.

### Stage 3: prefill the planner with approved screen context

- **During speech:** if the user has already approved the warmed tree or frame for this run, send it with the system prompt so the provider can prefill its prompt cache, leaving no goal and requesting no tool call. For llama-server this means reusing its prompt cache. The replication plan tracks `cache_n` and prefill time (ranked row 3). Whether this saves time on the local Qwen setup is untested and is an inference.
- **Not allowed:** prefilling with unapproved context. Prefill goes to loopback providers only (`ProviderEndpoint.isLoopback`) unless the user opts in per provider. It always passes through `SecretRedactor` (#12). It never sends partial transcripts.
- **Cancel:** an in-flight prefill is cancelled and its cache entry ignored on Stop or a stale snapshot. Cache entries are per run and never persisted.
- **Files likely touched:** `ChatPlanner.swift`, `AgentLoop.swift`, `SpeechPrefetch.swift`.
- **Test and measure:** a loopback fake provider asserts the request order (prefill, then the real request), that the prefill has no transcript, and that no prefill is sent before approval or after Stop. Report the Stage 0 metric with and without prefill, prompt tokens reused and wasted prefill requests.

## Privacy and safety

- **Local-only audio.** Use on-device Apple Speech only, as #11 already requires for corrections (`requiresOnDevice: true`). If on-device recognition is unavailable, these stages stay off. Audio is never streamed to a model.
- **Redaction.** Everything that leaves the Mac goes through `SecretRedactor` (#12), with the limits listed in that PR (front-app AX text only, no OCR).
- **Approval per image and tree.** This is unchanged. Warming moves reads earlier, not approvals.
- **Stale-snapshot invalidation.** Each warmed artifact is bound to a session ID, generation, PID and window. Any mismatch discards it. The "what changed" checks confirm the result after the action.
- **No speculative clicks.** Highlights are local, click-through and drawn only on approved elements.
- **Visible state.** The panel shows when listening and screen warming are active. Stop stays visible during dictation, as the replication plan's §3 recommends.

## Non-goals

- Wake word or always-on listening. #11 also excludes these.
- Cloud audio streaming or audio tokens sent to a model.
- Acting before the final transcript, or batching approvals for speed.
- Continuous full-desktop video. Capture stays window-scoped, as in #7 and #10.

## Open questions

1. When is a partial "stable"? Is it N agreeing revisions, a time window, or both? This needs replayed real speech, not `say` fixtures.
2. Should warming start on the first partial or on raw voice onset? Raw onset is earlier but warms the screen for noise. Wasted prefetch decides this.
3. Does prompt-cache prefill help a 1.7B model on `--ctx-size 4096` (README), or is the gain lost to cache eviction?
4. How does this interact with #11 corrections spoken during a run, when the screen is changing because of Tandem's own actions?
5. Does approval during speech belong in the UI at all, or should Stage 3 apply only to already-approved observations from earlier in the same run?
