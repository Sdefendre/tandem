# Secret redaction evidence

All secrets in these files are fake: fixed `FAKE0` filler and public test card numbers.

- `before-payload.png` / `after-payload.png`: the real request body `ChatPlanner.next()` sent to a loopback
  capture server (`harness/capture_server.py`), from `main` at `cecefc2` and from this branch, with the same
  goal, instructions and tool result (`harness/PayloadEvidence.swift`). Both are 1440×900. The fixed system
  rules and the tools list are elided from the rendering only.
- `before-screenshot.png` / `after-screenshot.png`: a synthetic window drawn at 2× with fake secrets at known
  positions, before and after the `SecretRedactor.cover → pixels → blackout` steps that `Input.capture` runs
  before JPEG encoding (`harness/ScreenshotEvidence.swift`). Not a live screen capture: it shows the pixel
  path, not Accessibility coverage of a real app. Both are 1440×900.
- `swift-test-output.txt`: per-test results of `swift test` on this branch.

To reproduce, copy the harness Swift files into `Tests/TandemCoreTests/`, start
`python3 -I harness/capture_server.py 18799 OUT/LABEL-body.json`, and run
`EVIDENCE_DIR=OUT EVIDENCE_LABEL=LABEL swift test --filter evidence`.
