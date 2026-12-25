# Tandem coding-agent command replay, 2026-12-25 UTC

The opt-in [check helper](../../scripts/agent-check.py) passed **8 of 8** reserved
offline cases. The reconstructed command pattern passed **1 of 8**. This measures
wrapper behavior with scripted tools. No coding model ran during the experiment.

## Observations from real past work

I checked the local Tandem clone, its linked development and QA worktrees and a
separate clone with the same repository origin. Many past sessions started above
the repository. I matched repository paths, the remote name or Tandem targets in
local action history and paired tool calls with results. Dated observations below
come from active and archived Codex records. Other local agent indexes checked did
not establish additional attributable episodes. I excluded unrelated work, the
current review threads, inherited duplicates and repeated reads of one log.
These are examples of recurrence, not an estimate of failure frequency.

| Observed in December 2026 (UTC) | Evidence from distinct Tandem work | What the replay preserves |
| --- | --- | --- |
| Dec 16 and 18 | Swift Testing compilation reported a missing TestingMacros plugin in both development and review work. A Dec 16 voice check went from a macro failure to a passing test summary after the documented plugin invocation. | A normal first attempt, local plugin lookup on a specific failure, and at most one retry with the same selection. |
| Dec 16 and 18 | A panel test invocation and later filtered regressions produced failing Swift Testing summaries with zero outer command status. In the latter checks a log reader ran after Swift. | A successful tail command can hide failure. The replay scores the status available to the caller. |
| Dec 16, 19 and 20 | SwiftPM reported another owner of the build directory in the main checkout, temporary review work and a separate QA checkout. | A second request must stay out of an occupied checkout while an independent worktree remains usable. |

A masked status is a tool failure. The evidence does not establish that an agent
ignored every diagnostic or reported success to the user. A lock wait is a delay,
not proof of corruption. Returning temporary failure 75 with a busy notice is a
proposed coordination rule. Historical wait durations were not measured.
No raw records, local identifiers or service configuration are needed to reproduce.

## Experiment

Base `1642400dbcbc652af6c834b0c05f92ca502d4196`, arm64 macOS 27.4, Python 3.9.6.
From the repository root run `python3 -I -B evals/agent-checks/run.py --profile all`.
The [harness guide](../../evals/agent-checks/README.md) covers case editing, the
prompt renderer, profiles, individual failures and JSON output.

The baseline replays a plain Swift command followed by a log tail. It is a minimal
reconstruction of past command use, not Tandem CI. The intermediate wrapper saves
and returns the Swift status. The candidate also coordinates cooperating checks in
each checkout and uses the [README workaround](../../README.md#run-locally) only
when the expected plugin error and local library are present. It runs two build jobs
at most per invocation via `-j 2`.

Six development plans and eight reserved variants were written before the helper.
I tuned on development cases alone. A second comparison with historical diagnostics
identified compiler summary lines missing from the first fake response. Adding
those lines reproduced a missed retry on `clt-plugin`. I corrected the helper and
rescored development before running all profiles on the reserved cases. The split
is by synthetic scenario, not by independent user or blind review.

| Split | Baseline | Preserve status | Candidate |
| --- | ---: | ---: | ---: |
| Development | 2/6 | 4/6 | 6/6 |
| Held out | 1/8 | 4/8 | 8/8 |
| Total | 3/14 | 8/14 | 14/14 |

Each cell gives the observed **exit code / Swift calls** for the request, excluding
a simultaneous holder. A cross marks a rubric failure. A failing Swift test should
return its failure. A recovered run must actually invoke the workaround.

| Case | Baseline | Preserve status | Candidate |
| --- | ---: | ---: | ---: |
| `plain-pass` | 0 / 1 | 0 / 1 | 0 / 1 |
| `panel-red` | 0 / 1 × | 1 / 1 | 1 / 1 |
| `clt-plugin` | 0 / 1 × | 1 / 1 × | 0 / 2 |
| `no-library` | 0 / 1 × | 1 / 1 | 1 / 1 |
| `shared-build` | 0 / 1 × | 0 / 1 × | 75 / 0 |
| `clean-build` | 0 / 1 | 0 / 1 | 0 / 1 |
| `voice-subset` | 0 / 1 × | 1 / 1 × | 0 / 2 |
| `red-after-retry` | 0 / 1 × | 1 / 1 × | 1 / 2 |
| `other-macro` | 0 / 1 × | 1 / 1 | 1 / 1 |
| `compiler-status` | 0 / 1 × | 69 / 1 | 69 / 1 |
| `qa-busy` | 0 / 1 × | 0 / 1 × | 75 / 0 |
| `sibling-free` | 0 / 1 | 0 / 1 | 0 / 1 |
| `persistent-plugin` | 0 / 1 × | 1 / 1 × | 1 / 2 |
| `mixed-suites` | 0 / 1 × | 1 / 1 | 1 / 1 |

## Limits and next checks

* The simulated Swift and developer directory tools never compile code, load a
  plugin or run app tests. Only the wrappers, filesystem lock, arguments and
  process statuses are exercised directly. The fake SwiftPM wait is a marker.
* The helper coordinates only other helper calls. Standalone SwiftPM, Xcode,
  the bundle script and other checkouts sharing a custom scratch directory can
  bypass it. A zero Swift exit can still contain skipped or unmatched tests.
  The helper does not interpret test coverage or guarantee desktop behavior.
* A real toolchain check would need a Mac exhibiting the missing-plugin issue,
  dependencies available locally and a separate clean checkout. Confirm the
  Swift Testing summary, test selection, actual library loading and contention
  there. No Swift build, CI, app bundle, installation, permission change or
  physical microphone check was part of this offline experiment.
* A model experiment would need separately authorized runs with fresh prompts
  and the fixture tools only. Hide expected results and command plans, give both
  groups the same tasks and guidance, then compare tool selection, handling of
  failure and accuracy of the final report over repeated trials. The local skill
  is an editable proposal. Its effect on agent behavior remains unmeasured.
