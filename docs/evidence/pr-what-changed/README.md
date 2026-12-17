# What-changed check evidence

`harness/render.sh` renders Tandem's real `PanelView` with a real `AppModel` to a 1440×900 PNG. A
scripted planner asks for `type_text "hello"` and then `key_combo tab`, and the real `AgentLoop` feeds its
events into the panel's trail. Approvals are granted automatically, so the trail shows the approval
request but no "Approved by you" row. The right-hand column shows the tool result text the planner
received for each action, which is what the provider would get.

No events reach the desktop. A stand-in executor replaces `MacExecutor`:

- After (this branch): `harness/Responder.swift` runs the real `MacExecutor` over a stand-in `Desktop`
  holding a one-field form. That covers the before snapshot, the focus and window checks, dispatch, settling,
  the after snapshot and `UIDiff`. The stand-in reacts to what is dispatched: typing fills Name, and after Tab
  focus moves to OK and the app clears Name, which is the regression case.
  `type_text` was approved and `get_ui_tree` is allowed, so its summary quotes window text. The Tab
  shortcut needs no approval, so the provider only gets counts and kinds for it.
- Before (`main` at `cecefc2`): `harness/main/Responder.swift` returns the fixed message `main`'s
  `MacExecutor` ends these actions with, "Action dispatched. Inspect the UI to verify." `main`'s panel
  shows no result text.

Each `Responder.swift` also supplies `approveAll`, because this branch's `Approval` takes the sharing notice
as a separate argument and `main`'s doesn't. The renders don't show the approval card, because approvals are
granted automatically. Before capture, the harness scrolls the trail to its latest rows,
because the trail's own scroll-to-bottom animation doesn't run when the screen is locked.

`render.sh` compiles a temporary copy of the app sources with `swiftc`, without the package or `.build`. In
that copy it removes the menu bar app's `@main` and drops `private` from `AppModel.record` and the `trail`
setter, so the harness can set the goal row and send events through the real trail code. It never changes
the checkout.

## Render

From a checkout of this branch on a Mac with Swift 6 and a logged-in desktop session:

```sh
git fetch origin main feat/what-changed-checks
git switch --detach origin/feat/what-changed-checks

# After: the branch head
docs/evidence/pr-what-changed/harness/render.sh . After docs/evidence/pr-what-changed/after-panel.png

# Before: main at cecefc2, built with this branch's harness
git worktree add --detach /tmp/tandem-main cecefc2
docs/evidence/pr-what-changed/harness/render.sh /tmp/tandem-main Before docs/evidence/pr-what-changed/before-panel.png
git worktree remove /tmp/tandem-main

sips -g pixelWidth -g pixelHeight docs/evidence/pr-what-changed/*-panel.png  # expect 1440 x 900
```

The panel's material background is drawn off screen and can look flatter than it does on a live desktop.
