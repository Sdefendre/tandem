// Evidence harness shim for main at cecefc2, which has no change check. Built by render.sh.
import TandemCore

/// MacExecutor on main ends press, set_value, type_text, key_combo and click_at with this fixed message.
@MainActor func makeResponder() -> @MainActor (Action) async -> ActionResult {
    { _ in ActionResult("Action dispatched. Inspect the UI to verify.") }
}

/// Grants every approval. main's Approval takes the action and the reason.
@MainActor func approveAll(_ action: Action, _ reason: String) async -> Bool { true }
