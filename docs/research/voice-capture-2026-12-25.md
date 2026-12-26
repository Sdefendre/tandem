# Live microphone and window capture, December 25, 2026

These checks ran on Apple silicon with macOS 27.4 and Swift 6.4.4. The starting point was the local launcher at `485f041` with the [permissions changes](permissions-2026-12-25.md).

## Running app

The restarted permissions build reported Accessibility and Screen Recording enabled and both voice permissions authorized. With Calculator closed and the goal field empty, start dictation and play “Open Calculator” through the MacBook Pro speakers. The built-in microphone picked up the phrase. The panel displayed “Open calculator”, ended dictation on silence and opened a real Calculator window. On a second run, speaking “Cancel” with a padded draft left the draft unchanged and did not start a task. The original draft was restored.

The first run also said there was no observed change. The executor had verified Calculator was frontmost but returned only text. The loop looked for a window diff. The patch compares the foreground process before launch with the process verified afterward and passes a Boolean to the loop. A missing or unchanged starting PID does not count as a switch. The completion includes no name from the previous app.

## Verification of the patch

Run the last command on an unlocked desktop. It injects a transcript and opens Calculator.

```sh
swift build -j 2
swift test -j 2
TANDEM_OUTPUT_DIR="$(mktemp -d)" scripts/bundle-app.sh debug
TANDEM_VOICE_E2E=1 swift test -j 2 --filter 'VoiceTests.finalTranscriptLaunchesCalculatorExactlyOnce'
```

The default run passed 418 tests and skipped 15 opt-in tests. The separate voice test passed and confirmed one launch. The debug app passed strict signature verification. Its ad-hoc signing requirement differed from the running build, so it was kept separate. The new completion message was tested in the rebuilt code. The physical microphone test used the original permissions build.

## Live capture

An external test harness linked TandemCore and used a disposable 560 × 340 point AppKit content view alternating between red and blue every 600 ms. Launch the fixture through MacExecutor, confirm its PID and focused window, then run LiveObservation at the default 2 fps. Decode the JPEGs in memory and sample the center until four alternating colors are observed. Stop and restart the stream on the same window and decline the image review.

Both the initial and patched runs produced four alternating 768 × 510 images. On the patched run the first app launch reported a switch, and the second one correctly reported no switch. The restarted stream produced another frame for review and stopped on rejection. Earlier attempts without the foreground target stopped safely. No image went to a provider. This checked actual ScreenCaptureKit frames through the core library. It did not run an image-sharing session in the menu-bar app.
