# Speech endpoint latency on the Mac mini, December 22, 2026

The 400 ms prototype reduced median time from the last word to a committed transcript by 308–330 ms across these four fixtures. [Raw measurements](speech-endpoint-2026-12-22.csv) compare main `8d74d73` against the implementation in `008c4a9` using the driver in `540b05b`. Each revision ran ten times per fixture. Times below are milliseconds.

| Fixture | Main median | Main p90 | Prototype median | Prototype p90 | Intact, main / prototype |
| --- | ---: | ---: | ---: | ---: | ---: |
| Short | 709.6 | 712.6 | 382.4 | 385.1 | 10/10 · 10/10 |
| Long | 716.3 | 722.0 | 386.0 | 387.9 | 10/10 · 10/10 |
| 300 ms pause | 712.6 | 717.3 | 386.9 | 388.0 | 10/10 · 10/10 |
| 500 ms pause | 713.7 | 719.6 | 406.0 | 428.7 | 10/10 · 10/10 |

The short request was “Open the calendar” and the long one was “Show me the weather in Boston tomorrow”. Both pause cases used “Open the calendar and [pause] show me tomorrow”. Neither revision cut off a pause or lost words.

Main used Apple’s final in all 40 trials. The prototype committed a stabilized on-device partial in all 40. Most of the improvement came from closing audio earlier. The measured improvement includes using different sources for the committed text. Apple’s time to finalize the prototype requests remains unknown. A partial can still omit words or differ from a later Apple final. The English guard can miss pauses after apparently complete phrases. The benchmark excludes physical microphone input, ambient noise, network recognition, app teardown, UI and downstream actions.

## Selecting the window

Pilot times in milliseconds, both trials per cell. All 24 prompts matched and the endpoint followed the last word. The pilot timed the candidate directly at the bridge callback. The comparison above includes the main-actor hop.

| Fixture | 350 ms | 400 ms | 450 ms |
| --- | ---: | ---: | ---: |
| short | 338.93, 339.58 | 383.66, 383.83 | 438.82, 443.28 |
| long | 341.08, 341.57 | 381.69, 379.55 | 447.94, 440.03 |
| pause300 | 368.51, 365.97 | 384.75, 383.98 | 443.57, 446.63 |
| pause500 | 426.54, 421.62 | 406.41, 425.49 | 448.44, 446.03 |

Late revisions extended the 350 ms wait on the 500 ms pause fixture to a median of 424 ms. At 400 ms the median was 416 ms, with 50 ms more room for a pause that lacks a trailing cue. A 450 ms window took 447 ms and preserved the same words. This motivated the 400 ms default. Two trials per cell cannot identify a universal optimum.

## Reproduce

I ran the comparison on an M4 Mac mini (Mac16,10) with macOS 27.3 (26C5056a) and Apple Swift 6.4.2. Run from the branch root with Python 3 and on-device en-US recognition available. The checked-in driver includes the main-actor hop for both the pilot sweep and the comparison.

```sh
tmp=$(mktemp -d /tmp/tandem-speech.XXXXXXXX)
git worktree add --detach "$tmp/main" 8d74d736e6f1bdd32e281e2d69d9f4dea85b26c2
(cd "$tmp/main" && swift build -j 1)
swift build -j 1
python3 scripts/speech/benchmark.py "$tmp/main" pilot.csv --windows 350 400 450 --runs 2
python3 scripts/speech/benchmark.py "$tmp/main" results.csv
git worktree remove "$tmp/main"
rmdir "$tmp"
```

- `say -v Samantha -r 180` writes files. `afconvert` produces mono 16 kHz, 16-bit PCM. Each part is trimmed to samples of absolute amplitude ≥52 (about −56 dBFS) to exclude padding and conversion noise. The two pauses insert 4,800 or 8,000 zero samples between the same trimmed parts. The clock for each latency starts at the end of the last non-silent sample, before two seconds of added zeros.
- The runner compiles each checkout’s actual `SpeechEndpoint.swift` and `Speech.swift` with Swift 6 and `-O`. Appending the driver to the latter in a temporary file gives it access to the private `AudioTapBridge`. Each trial uses one new process and one live, on-device `SFSpeechAudioBufferRecognitionRequest`. The driver delivers 20 ms buffers on real-time deadlines and forwards Apple partials to the bridge. It uses neither a URL recognizer nor an injected transcript.
- `eos_ms` is the end of speech on the fixture clock. The other times are milliseconds relative to that point. `endpoint_ms` records the bridge callback after `endAudio()`. `commit_ms` records when a transcript is available to submit, from Apple’s `isFinal` or the bridge’s candidate on the main actor. `last_change_ms` tracks changes to the partial. Block scheduling and the RMS detector can shift the measured latency relative to the nominal window.
- A trial is intact only if the endpoint is at or after the end of speech and the committed words match the whole prompt, ignoring capitalization, spacing and punctuation. Order alternates each round. Median averages the middle two values. Nearest-rank p90 is the ninth ordered value of ten.
