# Contributing to Tandem

Use macOS 14 or newer and a Swift 6 toolchain with Swift Testing. Start with
`swift build` and `swift test`, then run `scripts/bundle-app.sh debug`
for changes that affect AppKit, permissions or packaging.

Keep macOS behavior in TandemCore. Each new tool needs a schema, strict
decoder, policy decision, executor, trail entry and tests. Test approval
denial, cancellation and stale UI targets before exercising a real app.
Use a disposable document or an isolated user account. Never automate a
consent prompt.

For a pull request, include the macOS and Swift versions, tests run, and
exactly what was verified with a real model. State which permissions were
missing. Review every screenshot and log for personal information before
sharing. Never include keys, private conversations or raw API payloads.
