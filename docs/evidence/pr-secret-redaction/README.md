# Secret redaction evidence

Both builds used the same fake inputs and 1440×900 canvas. Before used main at
`cecefc2e0a017100a83f73a7d0006ca6ee072383`. After used the sources in this revision.
All four regenerated PNGs matched the previous images byte for byte.

| Scene | Before | After |
| --- | --- | --- |
| Provider request | [Original payload](before-payload.png) | [Masked payload](after-payload.png) |
| Synthetic account window | [Original pixels](before-screenshot.png) | [Masked pixels](after-screenshot.png) |

The [payload test](harness/PayloadEvidence.swift) sends a real `ChatPlanner.next()` request
to a [loopback server](harness/capture_server.py). Only the rendering omits the tools and fixed rules.
The captured After request contains four API key masks, two card masks and one mask each for the
SSN, JWT and private key. The meeting date, phone number, order number and JPEG data URL survive.

The [screenshot test](harness/ScreenshotEvidence.swift) draws a 2× window with known field frames.
The After build checks which five fields need coverage, including both halves of a split key.
It then runs `cover`, `pixels` and `blackout` before JPEG encoding. The Before build draws the
same window without a mask. These images do not exercise live Accessibility, focus changes or
ScreenCaptureKit window filtering.

## Local checks

[Swift Testing results](swift-test-output.txt) include all 51 package tests, sorted with timings
removed. The two evidence tests ran separately on each build. The sibling regression checks three
999-field inputs against a 500 ms limit per input. Five isolated debug runs of the entire test
took 102, 102, 102, 100 and 100 ms on the Mac mini with Swift 6.4.2. This measures the matching
and frame selection work, excluding live Accessibility reads and capture.

## Reproduce the images

1. Export `Package.swift` and `Sources` from the Before revision and the PR revision into separate
   scratch directories. Copy both Swift files from this revision's `harness` into each export's
   `Tests/TandemCoreTests` directory.
2. Create an output directory. Set `OUT` to its absolute path and `HARNESS` to the absolute path
   of this revision's `harness`. Run the following commands in the Before export.

```sh
python3 -I "$HARNESS/capture_server.py" 18799 "$OUT/before-body.json" &
EVIDENCE_DIR="$OUT" EVIDENCE_LABEL=before swift test -Xswiftc -DBEFORE --filter evidence
```

3. Run these commands in the PR export. Each loopback server handles one request.

```sh
python3 -I "$HARNESS/capture_server.py" 18799 "$OUT/after-body.json" &
EVIDENCE_DIR="$OUT" EVIDENCE_LABEL=after swift test --filter evidence
```

With standalone Command Line Tools on this Mac, the [Swift Testing workaround](../../../README.md#run-locally)
also needed the developer frameworks search path. For the package tests I ran

```sh
developer="$(xcode-select -p)"
frameworks="$developer/Library/Developer/Frameworks"
swift test --build-system native --disable-index-store --disable-xctest -j 2 \
  -Xswiftc -load-plugin-library -Xswiftc "$developer/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib" \
  -Xswiftc -F -Xswiftc "$frameworks" -Xlinker -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
```
