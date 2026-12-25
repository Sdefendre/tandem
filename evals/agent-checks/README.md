# Tandem coding-agent checks

This is an offline regression test for the commands an agent runs while developing
Tandem. It does not exercise the app's planner, a coding model or a real Swift compiler.
See [observations and results](../../docs/research/agent-checks-2026-12-25.md).

## Reproduce from the repository root

Use Python 3.9+ on macOS or Linux with `/bin/sh` and `tail`. No package install is needed.

```sh
# The original pattern is expected to return 1 for a failing score.
python3 -I -B evals/agent-checks/run.py --profile baseline --split dev
# Compare three actual command paths and gate on the candidate.
python3 -I -B evals/agent-checks/run.py --profile all
# Default regression check, machine-readable report, or one editable model input.
python3 -I -B evals/agent-checks/run.py
python3 -I -B evals/agent-checks/run.py --profile all --json
python3 -I -B evals/agent-checks/run.py --case voice-subset --context
```

A single profile exits 1 on any mismatch. Comparison mode prints every result
and exits 1 on candidate regressions. A correctly propagated failing Swift command
**passes** the evaluation. A zero exit after losing a failure **fails** it.

## What to edit

* [dev.json](dev.json) and [heldout.json](heldout.json) pair each prompt with a fixed
  command plan, fake tool responses and expected status and Swift invocation count.
  For another experiment, tune on development cases and reserve fresh variants
  before running a comparison. These published examples are now visible.
* [agent.json](agent.json) selects the wrapper, tools and optional [skill](SKILL.md).
  This is a minimal local configuration written for the evaluation. It changes no
  installed agent settings. `--context` renders the request, plan, project excerpts
  from README and CONTRIBUTING, tool names and skill, omitting responses and answers.
  Replay uses the structured plan. Editing prose changes the rendered prompt only.
* [replay.sh](replay.sh) reconstructs a successful log reader after Swift and
  the intermediate status fix. [agent-check.py](../../scripts/agent-check.py) is the
  proposed local helper. The harness copies it into a disposable checkout.
  Running that helper directly invokes real Swift and can resolve dependencies.
  Use the **harness** for offline work.
* [fake_tools.py](fake_tools.py) supplies synthetic diagnostics and codes in order.
  Add new responses there. [run.py](run.py) checks the child exit status, Swift
  arguments, invocation count, toolchain probes, contention and busy notice.
  Execution uses a private temporary directory, fresh environment and a PATH with
  fixture tools and a log reader. The fake package and plugin never compile or load.
  No transcripts, model keys, desktop access or network services are inputs.

For overlap cases a real first wrapper holds a fake Swift process until the
contender finishes. The fake tool records entry into a busy checkout instead of
sleeping on SwiftPM's lock. The other-worktree control must run concurrently.
A timeout or broken holder aborts the harness. A busy response is neither a build
failure nor a successful test. Wait for the owner or use another authorized checkout.
