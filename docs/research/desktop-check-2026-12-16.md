# Tandem desktop check, December 16, 2026

## Reference behavior

[OpenAI’s Mac guide](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) describes a top-center panel, Command–D for input switching, a minimizing X, Stop and double Escape. Its shortcut description differs from the [launch article](https://openai.com/index/meet-skydive/). Tandem follows the guide for minimizing and keeps Control–Option–Space by default to avoid replacing another shortcut.

The [builder thread](https://x.com/walidbou07/status/2132965484983443781) points to six projects. These are reference designs. No third-party implementation was imported from them.

| Project | Design to evaluate | Local outcome |
| --- | --- | --- |
| [Freefall](https://github.com/walidboulanouar/freefall) | Different modes for guidance and control, changed frames | Guide limits the tools available to the planner and executor. Live vision is read-only. |
| [Opensky](https://github.com/saadkamal/opensky) | Visible provider and action review | The mode menu shows the model and host. Sensitive actions retain the existing review flow. |
| [Altitude](https://github.com/carbongotfound/altitude) | Native input and interruption | Tandem stops on outside keyboard, scroll or click input during execution. Pointer motion checks for displacement. |
| [localdive](https://github.com/EschatiaLabs/localdive) | Independent verification | The local integration test compares temporary note contents with a random marker and checks the number of writes. General outcome verification remains incomplete. |
| [Opendive](https://github.com/BOT-HARI-01/opendive) | Streaming input and interruption | Tandem samples a window for local vision. Audio streaming and conversational barge-in remain open. |
| [OpenSkydive](https://github.com/nafisfaysal/OpenSkydive) | Guide without clicking | Tandem can highlight a control after checking its Accessibility identity and position. |

## Local evidence

macOS 27.3, Swift Package Manager, Qwen3 1.7B at the local loopback endpoint. A fresh Launch Services permission probe of the original app confirmed Accessibility, Screen Recording, Microphone and Speech after refreshing stale grants. The app was signed ad hoc. The rebuilt application has a different designated code requirement and needs separate approval.

The Swift Testing run passed 49 core and 4 app tests with TANDEM_LOCAL_E2E=1. Two tests used the real panel model, a visible AppKit panel, and local inference. They submitted goals programmatically with restricted tools, verified Finder status and a follow-up, exercised cancellation and reset, and created, read back and removed a disposable note. A malformed first turn in the note test initially stopped the run. A single fresh planning attempt before any execution fixed it. The release CLI separately reported Finder running with the default tool set.

These checks do not establish physical keyboard operation, human approval clicks, actual microphone transcription, live image interpretation or cross-app editing. The default Qwen model accepts text. The capture pipeline from [Tandem PR 7](https://github.com/Sdefendre/tandem/pull/7) requires a separate local vision model. Continuous full-desktop video, real-time speech-to-action and Skydive performance parity remain unverified or absent.

## Local vision check

The preinstalled Qwen3-VL 2B Q8 model and matching projector ran on 127.0.0.1 port 18652. The release CLI successfully requested list_apps from this model. A separate local image request read the real panel PNG. The transcript included “Finder is running.” but also repeated the heading and misidentified it as the final status on a narrower question. Treat its output as fallible. This was a saved-panel check, not a live desktop stream.

## Installed release and follow-up checks

After the user refreshed access for the rebuilt app, the running Permissions window and a new Launch Services probe both confirmed all four grants. The installed release transcribed speech and ran a typed Finder check. A disposable note created through the floating panel was selected in Finder and opened in TextEdit. The exact contents matched on screen and on disk. The test document was closed and cleaned up.

Guide targeted TextEdit and successfully performed an approved Accessibility inspection and highlight. The model repeated its previous Act answer instead of reporting the note contents. A separate live-vision attempt was stopped during review, before a frame was sent. The panel showed cancellation, and the original model and screenshot preferences were restored.

A spoken Calendar launch initially triggered an unrelated inspection. The follow-up source revision routes narrowly matched launch requests locally and isolates Guide history from Act. With the endpoint deliberately set to an unused loopback port, the rebuilt CLI opened Calendar from the spoken wording and Calculator from a second request. The action trail reported the intended foreground bundle IDs. All 56 core and 5 app tests passed with the local model enabled, including cancellation into a revised draft. These source changes require a new app build and renewed grants for ad-hoc signing.

## Voice release 9f8e4ed

[Vegaflow](https://vegaflow.dev/) describes a hands-free session with pause submission, local speech and follow-ups. Tandem accepts one utterance per activation. It asks Apple Speech for on-device recognition when supported. Otherwise Apple may process audio. Recent task context is bounded and held in memory. It does not train a personal model.

On macOS 27.3 and Swift 6.4.2, all 59 core and 10 app checks passed across the local and voice runs, including the separately gated Calculator test. The panel received a partial Calendar phrase, then a final Calculator request. It verified Calculator in front after 207 ms and ignored duplicate callbacks. That interval begins after transcription. A separate audio test detected a single endpoint 714 ms after the last 20 ms block containing a sample above 0.01 in magnitude. The test simulates the presence of a transcript. Neither check measures a live user speaking through the microphone.

```sh
mkdir -p dist
say -o dist/voice-fixture.aiff 'Can you please open my calculator?'
TANDEM_AUDIO_FIXTURE="$PWD/dist/voice-fixture.aiff" swift test --filter SpeechEndpointTests
TANDEM_VOICE_E2E=1 swift test --filter VoiceTests
```

The second test command activates Calculator. For a live check, choose Act, activate the mic and say “Open Calculator”. Pause without pressing Return, then check the foreground app and count the launches in the trail. Check that switching to typing before the pause leaves an editable draft.

## Synthetic visual recognition

[Christian Sparks describes two Skydive Fast tests](https://x.com/csparks1919/status/2132942884378972233) involving rapid number recall and clicking a green target. The following narrower probe grades independent images using Tandem’s chat transport. It performs no clicks, captures no windows and excludes capture, human review, tool planning and action time. Live vision in Tandem is read-only. These numbers cannot establish visual update rate or time to click.

Start a fresh instance of `scripts/local-vision.sh` and run `TANDEM_VISUAL_PROBE=1 swift test --filter VisualProbeTests` once. Repeating the test on a warm server can reuse cached images. The test issues serial requests and scores exact answers after trimming whitespace and ignoring case. Each target row has three circles, either one green or all red. All 32 JPEGs are distinct. The test checks for at least one correct answer per group. Use the printed scores to assess accuracy.

| Qwen3-VL 2B Q8 input | Exact digit strings | Median request | Correct target or none | Median request |
| --- | --- | --- | --- | --- |
| 224 × 224 | 8/8 | 134 ms | 8/8 | 116 ms |
| 448 × 448 | 3/8 | 373 ms | 8/8 | 350 ms |

This small result favors testing compact, targeted inputs. It gives no evidence that shrinking full desktop images will preserve small text.
