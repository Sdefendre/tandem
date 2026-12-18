// Evidence harness, not part of the package. Built by render.sh against this branch.
import CoreGraphics
@testable import TandemCore

/// A one-field form standing in for the desktop. Typing fills the focused field; Tab clears Name and
/// moves focus to OK, which is the regression case. No events are posted.
@MainActor private final class FormDesktop: Desktop {
    private var nodes = [UIAttributes(role: "AXTextField", title: "Name", focused: true),
                         UIAttributes(role: "AXButton", title: "OK")]

    var trusted: Bool { true }
    var front: (pid: pid_t, name: String)? { (4242, "Form") }
    func window(of pid: pid_t) -> WindowID? { WindowID(tag: 1) }

    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot? {
        let root = [UIAttributes(role: "AXWindow", title: "Form")] + nodes
        let tree = UITree(root: 0, attributes: { root[$0] }, children: { $0 == 0 ? Array(1..<root.count) : [] })
        return WindowSnapshot(tree, app: pid, window: window)
    }

    func forget() {}
    func settle() async throws {}

    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  highlight: @MainActor (CGPoint, String) -> Void) async throws -> String? {
        if case .typeText(let text) = action { nodes[0].value += text }
        if case .keyCombo("tab") = action {
            nodes[0].value = ""
            nodes[0].focused = false
            nodes[1].focused = true
        }
        return nil
    }
}

/// The real MacExecutor (capture, focus and window checks, dispatch, settle, capture, compare) over the
/// stand-in desktop.
@MainActor func makeResponder() -> @MainActor (Action) async -> ActionResult {
    let executor = MacExecutor(desktop: FormDesktop())
    return { action in
        do { return try await executor.execute(action) } catch { return ActionResult("Harness error.", failed: true) }
    }
}

/// Grants every approval. This branch passes the sharing notice separately.
@MainActor func approveAll(_ action: Action, _ reason: String, _ disclosure: String?) async -> Bool { true }
