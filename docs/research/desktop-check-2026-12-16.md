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
