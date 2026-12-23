# End-of-speech wait prototype, December 22, 2026

This note records a shorter silence window with an early candidate final. It is a prototype measurement, not a live-microphone result.

## What changed

Tandem used to wait about 700 ms of microphone quiet after a transcript existed, then call `endAudio()` and wait for Apple Speech to finish. The prototype:

- Prepares a candidate final after about 160 ms of quiet.
- Commits after 400 ms of quiet when the partial looks finished.
- Extends the wait to 700 ms when the partial ends mid-clause, on a trailing conjunction, or on a bare command verb such as “open”.
- Discards the candidate if speech resumes.
- Keeps one recognition request per microphone press. Apple’s `endAudio()` cannot be undone, so the live request stays open until the window commits.

`Settings.speechSilenceMilliseconds` defaults to 400. Set it to 700 to restore the old wait. There is no Settings control for this value.

## Environment

- macOS 26.6.2, Apple Swift 6.4.2, Mac VM
- Voice: Samantha, generated with `say`
- Speech Recognition authorization: not determined
- Microphone authorization: denied
- SpeechAnalyzer assets: unavailable
- Apple Speech file recognition produced no callbacks

Because Apple Speech could not run, the benchmark replays fixtures through `SpeechEndpoint` and a fake recognizer that takes 180 ms to produce a final after it is asked. Live end-of-speech-to-Apple-final latency was not measured.

## Reproduction

```sh
scripts/benchmark-end-of-speech.sh
```

The script writes fixtures under `dist/end-of-speech/`, including:

- a plain command
- `say` sentences with `[[slnc 300]]` and `[[slnc 500]]`
- a trailing “and” pause
- the same two clauses joined with exact 300 ms and 500 ms digital silence

Each mode was replayed 10 times. The fixtures are deterministic, so median and p90 match.

## Detector and fake-final latency

Last voiced audio is the last 20 ms block whose RMS is at least 0.01.

| Mode | Endpoint delay median / p90 | Fake final delay median / p90 |
| --- | --- | --- |
| Before: 700 ms window, final starts at commit | 700 / 700 ms | 880 / 880 ms |
| After: 400 ms window, final prepared during the gap | 400 / 400 ms | 400 / 400 ms |

The 880 ms before number is 700 ms of quiet plus the fake 180 ms finalizer. The after number is 400 ms because the fake finalizer starts during the remaining gap and is ready before commit.

On the live Apple path, `endAudio()` still happens at commit. A real Mac should therefore expect about 400 ms of quiet plus Apple’s own finalization time, unless that later measurement shows otherwise.

## Mid-sentence pauses

Samantha’s `[[slnc 300]]` clip had a 320 ms interior quiet gap. `[[slnc 500]]` had a 500 ms gap. Exact digital silence measured 340 ms and 540 ms after detector framing.

| Fixture | Before, 700 ms | After, 400 ms with guard |
| --- | --- | --- |
| Plain command | intact | intact |
| 300 ms pause, finished first clause | intact | intact |
| 500 ms pause, finished first clause | intact | cut after “Open Calendar” |
| 500 ms pause after trailing “and” | intact | intact |
| `say` 300 ms pause | intact | intact |
| `say` 500 ms pause | intact | cut during the pause |

A 500 ms pause after a finished-looking clause is longer than the new 400 ms window, so the guard does not hold it. A 500 ms pause after “and” stays open because the partial looks unfinished.

## Tests

`swift test` on this VM: 354 passed, 14 skipped, 0 failed. `LoopTests.testTimeout` passed in 1.103 seconds on this run and remains a known flake. The opt-in audio fixture test and the end-of-speech benchmark stay skipped unless their environment variables are set.
