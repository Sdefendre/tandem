# Tandem Gemini trials

[Results and limits](../../docs/research/gemini-agent-checks-2026-12-25.md) ·
[Saved decisions](gemini-results.json) · [Agent protocol](agent_trials.py)

## Verify without inference

From the repository root, use Python 3.9+ on macOS or Linux with `/bin/sh` and `tail`.

```sh
python3 -I -B evals/agent-checks/agent_trials.py
```

This reruns the saved choices against the fixture executables and checks observed
statuses, invocation counts and both grades. It requires no login, network or model
calls. The original [deterministic comparison](README.md) remains separate.

## How the live run worked

The driver used Google's Antigravity CLI with the `gemini-4-carbon-low` model.
It ran locally in a temporary workspace. Google processed synthetic requests,
sanitized project guidance and simulated observations. No source checkout or real
agent transcript was supplied. Each decision used a fresh CLI process. The
controller included the prior decisions and observations from the current trial
only. It never sent the expected status, expected attempt count, future tool
outputs or the answer-bearing case files.

The baseline had direct Swift, log tail, explicit plugin recovery and report
actions. The candidate added the [skill](SKILL.md) and a helper action. The
agent could ignore the helper. All checks had the same two-job limit. Exact
filter names were supplied as task details when needed. A manual plugin retry
is a single action that checks for the library and uses the README flags.
No generated shell commands are executed. The local controller translates the
model's structured actions to fixed argument lists. The fixture directory
contains synthetic files and fake Swift and developer tools.

A trial gets up to four decisions, including the final report. The original
scorer checks tool behavior, including arguments, recovery, collisions and the
last observed code. A separate grade checks the outcome and numeric exit the
agent would return to its caller. Both must pass. For an already busy checkout,
an immediate busy report with code 75 and no Swift calls is valid. A successful
report with no tool evidence cannot pass a normal check.

## Running another authorized experiment

The checked-in verifier cannot initiate live inference. For a new run use
`agent_trials.trials()` to select the paired cases and
`evaluate(case, profile, decide)` to drive them. The callable receives only
the sanitized prompt, profile name and decision index. Supply its prompt to
the CLI as a print request, use `schema(profile)` as the JSON schema and
return only the structured decision. Preserve one decision per request.
Keep receipts separate from the model's workspace.

The original run used `--no-server`, `--disable-slash-commands`, JSON output,
a session-only `useG1Credits=false` and an empty `modelProvider`. The CLI
used the existing consumer sign-in without API keys or paid fallback.
Native shell, file, network lookup and MCP tools were denied. Check available
plan quota and credit settings before starting and during any authorized
rerun. Stop if billing protection cannot be verified. Do not treat quota
deltas as a cost measurement or as usage attributable only to this experiment.
