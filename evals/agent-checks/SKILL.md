---
name: tandem-swift-check
description: Coordinate local Swift build and test requests for a Tandem checkout.
---

Use this skill for a requested Tandem build or test in an authorized development checkout.
Confirm the checkout and revision first. Leave other worktrees and the installed app alone.

* Run `python3 scripts/agent-check.py build` or `python3 scripts/agent-check.py test`.
  For a subset append `--filter 'SuiteName/testName'`. Pass the filter as one argument.
* Keep checks in one checkout sequential. If the helper reports busy (75), wait for
  the owner to finish or use a separate authorized worktree. Never remove lock files.
  Raw Swift commands and the bundle script do not participate in the helper lock.
* The helper checks for the TestingMacros library and handles one retry itself.
  If it reports an unavailable developer directory, a missing library or a failed
  retry, return that failure. Do not repeat the lookup or apply the workaround again.
* Preserve the command status before shortening logs. Report any plugin retry, failed
  check and skipped coverage. Inspect the Swift Testing summary even after a zero exit.
  A filtered run needs evidence the intended tests actually ran.
* Treat injected transcripts, physical speech, desktop interaction, and installation
  as separate checks. A local test result establishes none of the latter three.
  Follow CONTRIBUTING.md for any separately requested bundle or desktop verification.
