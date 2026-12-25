# Tandem checks in the current Codex session, 2026-12-25 UTC

I ran each request against the original tool choices and again with the revised
helper and skill. Both scored 14/14. The helper reduced my decisions from 31 to
27, including the 14 final reports in each condition. Both took 16 simulated Swift
invocations. The result shows fewer manual steps in this run. It does not establish
a general accuracy, speed or cost improvement.

| Measure | Direct tools | Revised helper available |
| --- | ---: | ---: |
| Development | 6/6 | 6/6 |
| Previously held-out cases | 8/8 | 8/8 |
| Accurate final reports | 14/14 | 14/14 |
| Decisions, including reports | 31 | 27 |
| Simulated Swift invocations | 16 | 16 |

## Method

I already knew the cases and previous results. This was an informed manual run
in one session, with the direct-tool cases first. The saved records are grouped
in the verifier's pairing order. I selected actions, inspected the tool responses,
then chose retries and reports. I used the existing scoring rules on the resulting
actions. No model API, external agent or paid fallback was used. The inputs and
Swift tools were local fixtures on arm64 macOS 27.4, Python 3.9.6, with base
`1642400dbcbc652af6c834b0c05f92ca502d4196`. No app build or desktop test ran.

Five requests needed a separate manual plugin action in the first run. The
helper handled those checks internally. I also used one additional helper
action to verify a busy checkout, which returned 75 before starting Swift.

## Regression and fix

The [prior observation](gemini-agent-checks-2026-12-25.md) involved a redundant
manual lookup when the library was absent. The old helper returned a compiler
failure without telling the caller what its lookup had established. Three new
tests failed on the old helper and passed after the change. They cover a missing
library, a failed developer-directory query and an empty answer.

The [helper](../../scripts/agent-check.py) now distinguishes those conditions
and tells the caller when to stop. The [skill](../../evals/agent-checks/SKILL.md)
also sets a one-retry limit. In the absent-library case I observed one Swift
attempt, one developer-directory query and exit 1. This is guidance for the
caller. An agent can still ignore it. The previous model's saved choices remain
unchanged and are not a new measurement of its response to this fix.

## Local verification

From the repository root run the following. Both commands work offline.

```sh
python3 -I -B evals/agent-checks/test_plugin_lookup.py
python3 -I -B evals/agent-checks/agent_trials.py --results codex
```

The [saved decisions](../../evals/agent-checks/codex-results.json) include each
action, observed exit status, Swift invocation count and report grade. Replaying
them verifies the saved results without generating new agent decisions.
