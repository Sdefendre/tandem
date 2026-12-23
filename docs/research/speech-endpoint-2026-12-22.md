# Time to Apple’s final transcript on the Mac mini, December 22, 2026

**The 400 ms window cut off all ten requests with a 500 ms pause after “calendar”.** Each final contained only “Open the calendar”. All ten requests survived the same pause after “and”. With the branch’s 700 ms override, all ten repeats after “calendar” were intact.

Both revisions waited for Apple’s final result. The five fixtures with all words preserved on both revisions finished 288–304 ms sooner at the median on the branch. [All 120 trials](speech-endpoint-2026-12-22.csv) compare main `8d74d736` with the code at `ce4d68c`. Times below are milliseconds from the end of the intended utterance to the committed final for intact turns only.

| Fixture | Main median | Main p90 | Main intact | Branch median | Branch p90 | Branch intact |
|---|---:|---:|---:|---:|---:|---:|
| Short | 695.7 | 706.7 | 10/10 | 404.1 | 413.1 | 10/10 |
| Long | 706.8 | 719.6 | 10/10 | 410.0 | 421.5 | 10/10 |
| After “and”, 300 ms | 699.6 | 714.2 | 10/10 | 411.1 | 416.7 | 10/10 |
| After “and”, 500 ms | 701.6 | 715.5 | 10/10 | 397.9 | 416.7 | 10/10 |
| After “calendar”, 300 ms | 702.5 | 716.3 | 10/10 | 404.6 | 412.4 | 10/10 |
| After “calendar”, 500 ms | 701.1 | 713.5 | 10/10 | — | — | 0/10 |

The dashes indicate zero intact turns. For those ten failed turns, the signed commit offsets were −1,198.5 ms median and −1,192.7 ms p90. Audio input had already closed before the second part began. These negative offsets measure premature submission.

The short command and the content-word pause have identical audio through “Open the calendar”. At 400 ms of quiet the recognizer has no evidence that more words will follow. Waiting for Apple’s final cannot recover words spoken after `endAudio()`. A longer window gives speakers more time to continue after a complete phrase.

## Fallback check

After the alternating comparison, I repeated only `content500` ten times on the same branch, injecting 700 ms into the driver in a scratch directory. This separate check uses the app’s setting parser without changing system preferences. All ten finals were “Open the calendar and show me tomorrow”, with a median of 695.8 ms and p90 of 698.7 ms.

Raw fallback latencies in run order (ms) were 695.23, 695.99, 694.33, 698.67, 696.41, 697.46, 700.78, 695.69, 693.18, 694.41.

## Method

I used an M4 Mac mini (Mac16,10), macOS 27.3 (26C5056a) and Apple Swift 6.4.2. The test uses on-device en-US recognition with one live `SFSpeechAudioBufferRecognitionRequest` per trial. It does not use a microphone, a URL recognition request or a simulated transcript.

- `say -v Samantha -r 180` writes each phrase to a file. `afconvert` produces 16 kHz mono 16-bit PCM. The generator trims padding at an absolute amplitude of 52 (about −56 dBFS) and joins the parts with 4,800 or 8,000 zero samples. Each fixture ends with another two seconds of zeros. The reference time is the end of the last non-silent sample, before this padding.
- The short prompt is “Open the calendar”. The long prompt is “Show me the weather in Boston tomorrow”. The four pause fixtures all say “Open the calendar and show me tomorrow”. `pause300` and `pause500` break after “and”. `content300` and `content500` break after “calendar” and share their entire first part with the short fixture.
- The runner compiles each revision’s actual `Speech.swift` and `SpeechEndpoint.swift` with Swift 6 and `-O`. Appending the driver to a temporary copy of the first file lets it use the private bridge and recognition callback. The branch injects the unset on-device default. The driver delivers 20 ms audio buffers on real-time deadlines and records the final on the main actor. The order of the two revisions alternates across ten rounds, with a fresh process per trial.
- In the CSV, `eos_ms` is the reference time on the fixture clock. Other times are signed offsets from that point. `endpoint_ms` records the callback after `endAudio()`, `commit_ms` the Apple final and `last_change_ms` the last change to the partial seen by the main actor. Buffer boundaries, scheduling and the RMS threshold can shift the measured delay relative to the configured window.
- An intact turn requires an endpoint at or after the reference time and the complete expected words after normalizing punctuation, case and whitespace. The median averages the middle two of ten values. Nearest-rank p90 is the ninth ordered value. The driver also prints signed offsets for all trials, including failures.

## Reproduce

Run from the branch root on a Mac with Python 3, Samantha and on-device en-US recognition available. The runner requires a new output path.

```sh
tmp=$(mktemp -d /tmp/tandem-final.XXXXXXXX)
git worktree add --detach "$tmp/main" 8d74d736e6f1bdd32e281e2d69d9f4dea85b26c2
(cd "$tmp/main" && swift build -j 1)
swift test -j 1
python3 scripts/speech/benchmark.py "$tmp/main" results.csv --runs 10
git worktree remove "$tmp/main"
rmdir "$tmp"
```

A single synthetic voice, a fixed set of words and two pause positions provide limited evidence. These trials exclude ambient noise, server recognition, physical microphone input, app teardown and downstream actions. The harness uses production callback routing but does not simulate a busy UI.

To reproduce the separate fallback check from the same root, run this after the comparison. Only the temporary driver’s injected preference changes.

```sh
python3 -B - <<'PY'
from pathlib import Path
from tempfile import TemporaryDirectory
from scripts.speech import benchmark as bench

with TemporaryDirectory() as temp:
    folder = Path(temp)
    source = (bench.HERE / "Trial.swift").read_text()
    assert source.count("setting: nil") == 1
    (folder / "Trial.swift").write_text(source.replace("setting: nil", "setting: 700"))
    bench.HERE = folder
    binary = bench.build(Path.cwd(), folder, False)
    clip = next(c for c in bench.fixtures(folder) if c[0] == "content500")
    for _ in range(10):
        print(bench.measure(binary, clip))
PY
```
