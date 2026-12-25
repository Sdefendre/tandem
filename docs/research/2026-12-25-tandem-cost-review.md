# Tandem cost and latency review · 25 December 2026 UTC

Base `1642400dbcbc652af6c834b0c05f92ca502d4196`. Detached local worktree. Measurements on Apple M4 Pro, arm64, macOS 27.4, Apple Swift 6.4.4, debug configuration. Other builds shared this Mac. Timings below describe isolated components and include scheduling noise. The tests and probes used stubs and synthetic fixtures. No model was invoked, no desktop was captured and no app was installed.

**Priorities.** Review patches 1 and 6 first for the clearest local CPU reductions, and patch 2 if a restricted tool list and Gemini Decision 2 are used in practice. The largest unresolved input cost is repeated task history. The available billing data cannot establish dollar savings.

## What was observed

* The Swift package uses local macOS services and optional HTTP inference. I found no database client, backend scheduler, telemetry sink, paid storage or hosted service managed by the repository. The default planner is a loopback Qwen profile. Actual endpoint selection, whether a local proxy forwards requests, and actual hosting charges are unknown.
* The GitHub Actions API returned 165 Swift runs created from Dec 1 to the Dec 25 check, first on Dec 14 and last on Dec 23 UTC. There were 105 pull request runs and 60 push runs. The latest results were 159 successes and 6 failures. The run-attempt numbers sum to 168. The [pinned push job](https://github.com/Sdefendre/tandem/actions/runs/51443346044) took 181 seconds on macos-latest, from 21:34:10 to 21:37:11 UTC on Dec 23. That one duration cannot establish the other runs' duration or any billed amount. The repository has one push/PR workflow with no scheduled runs.
* A read-only December GitHub usage request filtered for Tandem returned HTTP 404 with a missing user-scope diagnostic. No scope was added. No project-tagged model usage export, price agreement, invoice or project billing connection was available. ChatPlanner does not persist token usage. VisionBenchmark can report prompt tokens only when the server supplies them. Historical local demos and speech timing fixtures do not establish provider spend.
* The optional Gemini decision happens after both local routes miss and before the configured planner. Its timeout is one second. A successful local match can avoid the planner entirely. A miss or classifier error can add a request and delay before the first planner turn. A successful streamed response is not retried. Explicitly unsupported streaming can add one buffered retry, after which the run stays buffered. Ordinary JSON replies are consumed directly.

## Measured outcomes

| Workload | Process CPU per operation, before → after | Wall time per operation, before → after |
|---|---:|---:|
| Selected 768 × 432 frame | 2,950.7 → 180.9 µs | 5,428.9 → 198.8 µs |
| Static frame control | 1,196.0 → 690.1 µs | 1,225.3 → 716.2 µs |
| 160-node internal tree | 26,580.0 → 14,926.2 µs | 34,354.7 → 15,996.0 µs |
| 160-node full inspection control | 26,671.2 → 15,244.5 µs | 32,562.8 → 16,097.0 µs |
| Identical 160-node states | 767.6 → 42.4 µs | 830.9 → 42.5 µs |
| One changed field | 942.4 → 505.9 µs | 999.2 → 506.0 µs |
| 159 changed fields | 20,723.7 → 797.3 µs | 24,137.0 → 797.4 µs |
| 159 changed look-alikes | 15,035.7 → 2,896.7 µs | 15,284.0 → 2,898.9 µs |
| Ordinary four-letter command | 630.0 → 505.8 µs | 630.2 → 505.8 µs |
| Short spelling lookup | 882.6 → 643.0 µs | 1,020.2 → 643.5 µs |
| Long spelling lookup | 2,845.0 → 830.8 µs | 2,996.6 → 834.5 µs |
| Repeated request dictionary | 383.8 → 283.6 µs | 556.3 → 286.0 µs |
| Full small request serialization | 521.3 → 410.3 µs | 692.8 → 418.5 µs |
| Serialization with 256 KiB binary fixture | 1,300.2 → 964.5 µs | 1,300.5 → 980.8 µs |
| Serialization after 16 observations | 10,005.0 → 7,943.0 µs | 10,986.9 → 7,972.0 µs |

The table reports the median of three run medians per variant. Each run used a warm-up batch and seven timed batches per workload. Runs followed base, revised, revised, base, base, revised. The process clock includes work on other threads within the probe. It excludes a separate provider. Wall time is sensitive to concurrent jobs. The static frame, full inspection and ordinary word are controls. Treat small differences as noise.

* Alternating 96 synthetic 768 × 432 samples exercised the change path. That path previously encoded one stream JPEG each time and now encodes zero. The last queued JPEG was 6,079 bytes. Process CPU per selected sample was 2,950.7 → 180.9 µs. Static samples still undergo luma selection.
* In the restricted-route test, the Decision 2 stub received three impossible requests and two eligible ones. After the change only the two eligible requests remain. The three fallback planner lookups still occur. Blocked open and repeat went from two resolver calls to zero. No paid traffic was generated.
* The synthetic app with 10 menus, 10 submenus and 200 items previously triggered 1 menu-bar lookup, 221 child-list reads and 220 title reads. The new cache makes none of these 442 extra calls. For the synthetic 160-node window, internal rendered bytes were 23,503 → 0 and inspection bytes were 23,503 → 23,503. Internal tree preparation used 26,580.0 → 14,926.2 µs of process CPU. Full inspection moved by a similar amount in the same runs, so only the avoided calls and formatting are reliable here.
* A fixture with 40 matching controls resolved the second ordinal to e2 both times. Position callbacks fell from 40 to zero on this path. Constructing the prompt still requested all 40 hints. These counts measure geometry callbacks. Actual macOS messages can vary.
* A 256 KiB deterministic binary fixture produced 361,979 → 356,516 encoded request bytes with the same decoded payload. Building the repeated request dictionary used 383.8 → 283.6 µs of process CPU. For 16 requests on the default text planner, the code implies 18 schema builds instead of 288. The separate image probe enables 19 tools. All requests still include the schemas.
* With 159 distinct edited fields the report still counted 159 changes. Full string redactions for report descriptions fell from 795 to 15 and process CPU was 20,723.7 → 797.3 µs. With 159 changed look-alikes CPU was 15,035.7 → 2,896.7 µs. All 400 seeded report comparisons matched.
* With a 96-token vocabulary, process CPU for the 108-character transcript including vocabulary construction was 2,845.0 → 830.8 µs. For the shorter 13-character case it was 882.6 → 643.0 µs. All 250 seeded comparisons matched.

## Control measurements

The initial comparison showed small slowdowns in full inspection, one-field edits and long histories. A second probe allocated the before and after arrays separately and reversed the execution order. The median process CPU times below cover three runs per variant.

| Control | Before → after |
|---|---:|
| Equal but separately allocated window states | 755.0 → 100.8 µs |
| One edit at the start | 922.0 → 864.4 µs |
| One edit at the end | 926.0 → 917.1 µs |
| Full inspection | 26,108.7 → 26,956.3 µs |
| Request after 16 observations | 15,837.6 → 14,807.2 µs |
| One eligible spelling word | 970.4 → 950.2 µs |

These controls support the equal-state shortcut. Small edits, full inspections and long histories have no reliable latency improvement here. In the initial runs (`dist/review/results/initial/`), grouping spelling candidates for a single eligible word cost 685.1 µs versus 640.8 µs for the baseline. The final revision scans a single word directly. The measurements above and the main table cover that final revision.

The static-frame control also moved from 1,196 to 690 µs despite the same luma comparison. This limits causal claims even for apparently large timing differences. In the initial run the static control was nearly flat at 717 → 705 µs while the selected path moved from 2,515 to 174 µs. The 159-edit case moved from 12,614 to 810 µs in that run. These two improvements held across both rounds. The raw counts and decoded data are stronger evidence than the exact speed ratios.

## Checks against each proposed change

| Patch | What could make the change wrong | What the check found |
|---|---|---|
| 1 | The queued JPEG could supply pixels to the model or the approval dialog. | Only the timing fields reach the fresh capture. The test checks masks from both sides of that capture. Static refresh and supersession remain covered. |
| 2 | Classifying a miss could find a control that appeared late. | Both eligible cases still made requests, including a button that appeared during the stub response. Only unusable target phrases with no free-form shortcut or scroll option skipped the request. |
| 3 | Menu data or rendered lines could be needed for spelling or a real inspection. | No production reader used the separate menu inventory. The masked nodes and identifiers remain available without text. The inspection control still rendered the full window. |
| 4 | Coordinates could determine which control an ordinal means. | Sorting uses IDs. A visible prompt still gets positions, redacted labels and fallback hints. |
| 5 | Tool lists can vary by session and JSON escaping might affect provider input. | The test separates live, restricted and ordinary planners. Decoding recovered the original image bytes. The outgoing messages still pass through redaction each time. |
| 6 | Early exits could hide incomplete reads, change counts or pair the wrong row. | The identity and completeness checks, duplicate tests, separate allocations and 400 report comparisons retained the same outcomes. |
| 7 | Index setup could outweigh the scan, or merge distinct numeric labels. | One-word input now bypasses indexing. The tests cover leading zeroes and ambiguity. The 250 seeded spelling cases matched. |

## What could affect the bill

A deployment with N requests matching the restricted-tool test conditions and an enabled classifier would avoid N decision requests. At an effective marginal price of P per such decision, the projected reduction is N × P. Neither input is known. Normal unrestricted profiles, disabled classification and exact local matches do not receive that reduction. The configured planner can still run. Encoding fewer bytes for the same decoded JSON is a transport saving, with no demonstrated decrease in model tokens. Local CPU reductions cannot establish lower energy use or hosting spend.

## Remaining costs and proposals for review

* With one 6,000-character tool observation after each request and no images, synthetic request sizes grew from 6,617 bytes at turn 1 to 49,817 at turn 8 and 99,205 at turn 16. The 16 serialized bodies totaled 846,494 bytes before and 846,478 after. Slash encoding saved just one byte per text request. The full redaction pass and wire history both grow with the task. Ordinary approved stills also remain in active history. Live images already last one turn. Earlier completed conversations are limited to eight turns and 2,500 characters, separate from in-run history. Consider a measured active-history budget, image expiry or reuse of immutable redacted messages only after reviewing task quality, cross-message edits, redaction boundaries and privacy. No transcript, image, key or response cache was added.
* The app waits 250 ms for focus handoff in the non-launch path. Launch and workspace helpers perform their first focus poll after 100 ms. Settling can poll every 25 ms within a 180 ms budget plus the read itself. These are configured delays. Shortening them can miss focus changes, alter approval safety or misreport effects. Profile this separately with disposable windows before changing it.
* App activation currently attaches observers for up to 24 cached processes. Consider demand-based attachment after measuring cold-start latency, misses and invalidation on a real Mac. No TTL increase or sharing across focus, approval, input, redaction or capture boundaries. No billing, auth, key, permission, migration, data deletion, workflow, provider or account changes.
* To calculate money later, provide a sanitized Tandem-specific count and rate by model and classifier with discounts and cache hits, and repository-specific billed runner minutes. Any new collection needs review. Aggregate counters would be sufficient. No raw goals, labels, images or transcripts are needed.

## Repeat review

1. Followed the app, CLI and MCP paths from input to provider or desktop. Found the discarded live JPEG, unused menu traversal, repeated schema building and request escaping, unnecessary lookups for disallowed targets, formatted tree text and descriptions for changes outside the visible list.
2. Followed the same operations from their consumers back to the data source. This exposed unused ordinal and no-chooser geometry, repeated look-alike scans, and numeric-token splitting for overlapping spelling candidates.
3. Rechecked the network and storage path on the revised source. MCP captures its tool list once. Decision 2 has a shared ephemeral transport. Planner sessions are run-scoped. Removing another round trip would change classification, tool results, history or streaming fallback. CLI JSONL omits assistant fragments, MCP defaults to warnings, and the app trail is capped. No further worthwhile low-risk change.
4. Rechecked the desktop and idle path by lifetime and cancellation. Foreground checks across awaits and both mask reads protect the approved target. Change reporting already reuses the last settlement read. The cursor sampler runs during dictation, luma selection suppresses static frames and only the latest change is queued. Approval polling and helper shutdown have bounded roles. No further worthwhile low-risk change.

## Reproduction and review

The draft PRs (`dist/review/PRs.md`), individual patches (`dist/review/patches/`), combined patch (`dist/review/tandem-cost-1642400d.patch`), usage summary (`dist/review/results/usage.json`), raw samples (`dist/review/results/`) and probe (`dist/review/Probe.swift`) are local review artifacts. The combined patch covers the application, tests, README and live guide. This dated note and the evidence folder travel separately.

Use independent debug builds of the pinned source and the fully patched source. Leave the shared snapshot untouched. On this Mac the prepared baseline objects are under `.build/audit/base` in the review worktree. To reproduce the component comparison, set BASE to a private build of the pinned source and PATCHED to this worktree. From its root, run these commands with optional model and desktop tests disabled. No model server is needed.

```sh
set -eu
tmp=$(mktemp -d)
dist/review/compile.sh "$BASE" "$tmp/before" -D BASELINE
dist/review/compile.sh "$PATCHED" "$tmp/after"
python3 dist/review/menu-probe.py "$BASE"
python3 dist/review/menu-probe.py "$PATCHED"
"$tmp/before" --parity > "$tmp/before.out"
"$tmp/after" --parity > "$tmp/after.out"
cmp "$tmp/before.out" "$tmp/after.out"
for variant in before after after before before after; do
  "$tmp/$variant" >> "$tmp/$variant.txt"
done
```

Run the controls and compute fresh medians in the same private directory. The summary script (`dist/review/summarize.py`) reads the files beside its copy in that directory.

```sh
PROBE=Control.swift dist/review/compile.sh "$BASE" "$tmp/control-before" -D BASELINE
PROBE=Control.swift dist/review/compile.sh "$PATCHED" "$tmp/control-after"
for variant in after before before after after before; do
  "$tmp/control-$variant" >> "$tmp/control-$variant.txt"
done
mkdir "$tmp/results"
cp "$tmp"/*.txt "$tmp/results/"
cp dist/review/summarize.py "$tmp/"
python3 "$tmp/summarize.py"
```

The menu probe extracts the pinned traversal and substitutes a counting reader. It checks for absence of that traversal in the revised file. The main probe uses in-memory Core Video buffers, fake tree nodes, mock geometry and deterministic bytes, never a user's data. Re-run the new routing tests against the pinned implementation to observe the redundant requests via URLProtocol. The baseline failure excerpt (`dist/review/results/baseline-tests.txt`) uses the original slash-size assertion. The final test checks the actual base64 bytes directly so a change in Foundation defaults cannot invalidate it.

Local verification passed with SwiftPM using lockfile versions and a private copy of cached dependencies. The two-job debug build and serial test run finished successfully. Of 392 test functions reported, 380 ran and passed and 12 opted out. The test excerpt (`dist/review/results/verified-tests.txt`) lists those gates. I updated two redaction assertions that assumed escaped slashes to compare the exact decoded screenshot URL. The raw secret checks remain. The isolated debug bundle at `dist/verified-preview/Tandem.app` passed the script's signing verification. Both builds emitted Command Line Tools linker warnings about unused search paths. The isolated wrapper's skip-update flag also produced a deprecation warning. No new compiler diagnostics appeared in the source.

The seeded differential probe compared exact report text, counts, change flags and corrected transcripts across 650 fixtures. The outputs matched byte for byte. I did not exercise physical voice, an installed app, a live screen, a real provider, permission prompts or a release build. The opt-in UI, microphone, audio, visual and live integration checks remain for an authorized Mac test session.

The pinned remote CI result predates the patches. Each future PR needs the macos-latest Swift job, review of its individual risk notes, then a fresh combined build after rebasing shared files. Patches 2–4 touch MacExecutor, 2 and 4 share LocalCommandRouter, 3 and 6 share UIDiff, and 4 and 7 share IdaUXTests. The seven patch files apply independently to the pinned index and, applied sequentially to a private baseline copy, reproduce all 22 tracked file changes. There were no commits, pushes, remote edits or deployments.

