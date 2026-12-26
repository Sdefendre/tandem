# Permissions window checks, December 25, 2026

These checks ran on Apple silicon with macOS 27.4 and Apple Swift 6.4.4, starting from the local launcher revision `485f041`. No model or network service was required for the permissions checks.

## Reproduce

Run the last command on an unlocked desktop. It opens test windows, injects permission states and exports only the test window. It never requests a macOS grant.

```sh
swift build -j 2
swift test -j 2
TANDEM_OUTPUT_DIR="$(mktemp -d)" scripts/bundle-app.sh debug
TANDEM_RENDER_EVIDENCE="$(mktemp -d)" swift test -j 2 --filter PermissionTests
```

## Results

- With the status reads inside the original SwiftUI row builder, a simulated external grant went four seconds without any of the four statuses being read. The two window exports were byte-for-byte identical. Reading the four values before building the rows fixed the refresh. The final exports showed initial, mixed and fully allowed states.
- The request tests covered a failed Accessibility or Screen Recording request, a later grant and revocation, overlapping clicks, and a stale request button. The panel check closed setup, verified the task panel was visible and idle, and submitted “18 times 4”. The result was 72.
- The default suite passed 416 test functions and skipped 15 opt-in functions. All four permission tests passed in the focused run, including the previously skipped window check. The debug bundle passed strict signature verification. The command line tools emitted linker search path warnings during the build.
- Separate Launch Services runs of the bundled app with `--permissions` reported Microphone and Speech Recognition allowed for the original launcher preview, with Accessibility and Screen Recording unavailable. The new ad-hoc preview had neither desktop grant and both voice permissions were undetermined. The previews had different signing requirements.

The fully allowed window was a simulation. The checks did not change privacy settings, exercise a real permission prompt, record audio or verify live screen capture or cross-app control. Existing app bundles were preserved.
