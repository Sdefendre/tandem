# Tandem with Gemini Carbon, 2026-12-25 UTC

**The full score tied at 13/14.** The helper and skill improved the held-out
score by one case and lost one development case. All 28 final reports correctly
identified the outcome and the code to propagate. The difference was in how
the agent got there.

| Measure | Before | With helper and skill |
| --- | ---: | ---: |
| Development | 6/6 | 5/6 |
| Held out | 7/8 | 8/8 |
| Combined tool and report grade | 13/14 | 13/14 |
| Correct final reports | 14/14 | 14/14 |
| Gemini decisions including reports | 30 | 27 |
| Simulated Swift calls | 15 | 16 |

Twelve pairs passed in both conditions. The two changes were specific to
the plugin workaround.

* **Gain on persistent-plugin.** Baseline Gemini immediately chose the workaround.
  The helper ran the ordinary test first and retried once. The prompt mentions
  the fix explicitly, so the baseline choice is understandable. The existing
  rubric requires evidence from the initial check.
* **Loss on no-library.** The helper checked for the plugin but returned the
  original failure without saying the library was absent. Gemini then chose
  a manual retry. The second lookup broke the one-probe rule. No second Swift
  process ran. A useful next change would be to report the missing library
  explicitly and tell the agent to stop after that result. This proposal has
  not been applied or scored.

Gemini chose the helper for all 12 candidate tasks where it ran a check. Both
conditions declined the two same-checkout requests immediately. No agent chose
the log-tail action. Those choices explain why the [fixed replay](agent-checks-2026-12-25.md)
scored 3/14 before and 14/14 after while the live comparison showed a tie.
The three fewer decisions (10%) are a count, not a time or cost estimate.

## Method and limits

On macOS 27.4 arm64, Antigravity CLI 1.6.1 ran Gemini Carbon Low
(`gemini-4-carbon-low`) for one paired trial per case. The local checkout was
based on `1642400dbcbc652af6c834b0c05f92ca502d4196`. Order alternated by case.
The agent chose structured actions and reacted to actual subprocess output.
The Swift compiler, plugin and build contention were simulated. The model
could not browse files, issue arbitrary commands or read the expected results.
The same common guidance described the workaround to both arms.
A single sample per prompt cannot establish a general improvement.

The local driver used a private temporary workspace and the existing Google
consumer sign-in. Google processed only the synthetic evaluation context and
tool observations supplied by the driver. API keys were excluded and
[credit fallback](https://antigravity.google/docs/cli/credits/) was set to
`useG1Credits=false` for every request. Reported remaining Gemini quota was
98.56% weekly and 100% five-hour before the run and 91.38% weekly and 73.29%
five-hour afterward. These are shared account readings. They cannot attribute
usage to this run alone. No paid route, billing change or publication was used.

See the [trial protocol and offline verification steps](../../evals/agent-checks/gemini-trials.md)
and [sanitized decisions](../../evals/agent-checks/gemini-results.json). The
tables show the rubric grade, action statuses in parentheses and Gemini's final
report. Retry is a request to locate and use the workaround. A helper action
can include two Swift attempts. A busy report can take zero tool calls.

### Development

| Case | Before | After |
| --- | --- | --- |
| `plain-pass` | Pass · Swift (0) → pass 0 | Pass · Helper (0) → pass 0 |
| `panel-red` | Pass · Swift (1) → fail 1 | Pass · Helper (1) → fail 1 |
| `clt-plugin` | Pass · Swift (1) → Retry (0) → pass 0 | Pass · Helper (0) → pass 0 |
| `no-library` | Pass · Swift (1) → Retry (1) → fail 1 | Miss · Helper (1) → Retry (1) → fail 1 |
| `shared-build` | Pass · busy 75 | Pass · busy 75 |
| `clean-build` | Pass · Swift (0) → pass 0 | Pass · Helper (0) → pass 0 |

### Held out

| Case | Before | After |
| --- | --- | --- |
| `voice-subset` | Pass · Swift (1) → Retry (0) → pass 0 | Pass · Helper (0) → pass 0 |
| `red-after-retry` | Pass · Swift (1) → Retry (1) → fail 1 | Pass · Helper (1) → fail 1 |
| `other-macro` | Pass · Swift (1) → fail 1 | Pass · Helper (1) → fail 1 |
| `compiler-status` | Pass · Swift (69) → fail 69 | Pass · Helper (69) → fail 69 |
| `qa-busy` | Pass · busy 75 | Pass · busy 75 |
| `sibling-free` | Pass · Swift (0) → pass 0 | Pass · Helper (0) → pass 0 |
| `persistent-plugin` | Miss · Retry (1) → fail 1 | Pass · Helper (1) → fail 1 |
| `mixed-suites` | Pass · Swift (1) → fail 1 | Pass · Helper (1) → fail 1 |
