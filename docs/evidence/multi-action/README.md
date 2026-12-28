# Multiple calls in one reply

These captures show Tandem’s SwiftUI task panel after the same two-call SSE reply. The fixture proposes typing “Draft” followed by a short wait. The approval callback declines. A synthetic editor fails the test if either action reaches execution. The Before run uses `0f8a909`. The After run uses the implementation on this branch.

The fixture runs the real planner, agent loop, event recorder and panel. AppKit renders the panel in an offscreen window on a neutral background. The desktop canvas measures 1280 × 800. The narrow canvas measures 390 × 844 and fits the same fixed-width Mac panel to the available width. It does not represent a mobile app. No desktop pixels or user sessions are captured.

## Reproduce the panels

Use a disposable checkout of each revision with the harness from this directory. Set `harness` to the absolute path of `StreamEvidence.swift`, `output` to an existing directory and `label` to `before` or `after`.

```sh
cp "$harness" Tests/TandemAppTests/StreamEvidence.swift
STREAM_LABEL="$label" STREAM_OUTPUT="$output" swift test -j 2 --filter StreamEvidence
rm Tests/TandemAppTests/StreamEvidence.swift
```

## Reproduce the execution order

```sh
swift test -j 2 --filter oneRequestRunsTwoActionsBeforeTheTerminalFrame
```

The fake provider sends only the first arguments and the second header. The executor’s first success releases the second arguments and third header. Its second success releases the last arguments and the finish frame. The provider never sends `[DONE]`. The next request must contain one assistant message with three calls followed by three matching tool results.

```text
receive 0 + header 1 → executed list_apps → receive 1 + header 2 → executed clear_annotations → receive 2 + finish → executed wait
```

The original planner stopped at the second header without executing a call. The fixture measures causal order. It makes no claims about a provider’s latency.
