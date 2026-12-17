// Evidence harness, not part of the package. Built by render.sh against this branch.
@testable import TandemCore

/// Fake snapshots of a one-field form around each action. Typing fills Name; after Tab, focus moves
/// to OK and the app clears Name.
@MainActor private final class ScriptedWindows: WindowSource {
    var states: [WindowState]

    init() {
        func form(_ name: String, nameFocused: Bool) -> WindowState {
            WindowState(app: 4242, window: 1, nodes: [
                UIAttributes(role: "AXWindow", title: "Form"),
                UIAttributes(role: "AXTextField", title: "Name", value: name, focused: nameFocused),
                UIAttributes(role: "AXButton", title: "OK", focused: !nameFocused)
            ])
        }
        states = [form("", nameFocused: true), form("hello", nameFocused: true),
                  form("hello", nameFocused: true), form("", nameFocused: false)]
    }

    func capture() async -> WindowState? { states.isEmpty ? nil : states.removeFirst() }
}

/// MacExecutor's change check around each action, with fake snapshots and no posted events.
@MainActor func makeResponder() -> @MainActor (Action) async -> ActionResult {
    let windows = ScriptedWindows()
    return { _ in
        let before = await windows.capture()
        return await windows.result(since: before)
    }
}
