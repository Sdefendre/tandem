import AppKit
import ApplicationServices

/// What one read of a window produced.
struct WindowSnapshot {
    var text: String
    var descriptions: [String: UIAttributes]
    var state: WindowState

    init<Node>(_ tree: UITree<Node>, app: pid_t, window: WindowID) {
        text = tree.text
        descriptions = tree.descriptions
        state = WindowState(app: app, window: window, nodes: tree.ordered, incomplete: tree.incomplete)
    }
}

/// MacExecutor's boundary with macOS: the front app and window, Accessibility reads, and input events.
/// Tests substitute a desktop that reacts to the dispatched action.
@MainActor protocol Desktop: AnyObject {
    var trusted: Bool { get }
    var front: (pid: pid_t, name: String)? { get }
    /// The focused or main window of `pid`.
    func window(of pid: pid_t) -> WindowID?
    /// Reads `window`, which belongs to `pid`, whatever is frontmost meanwhile. With `keep`, the element
    /// references replace those `dispatch` can act on.
    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot?
    /// Drops kept element references.
    func forget()
    /// Sends the action to `pid`. Returns a failure message, or nil once the action is dispatched.
    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  highlight: @MainActor (CGPoint, String) -> Void) async throws -> String?
    /// Gives the app time to react before the second read.
    func settle() async throws
}

@MainActor
final class MacExecutor: Executor {
    var highlight: @MainActor (CGPoint, String) -> Void = { _, _ in }
    private let workspace = NSWorkspace.shared
    private let desktop: Desktop
    private let ownPID: pid_t
    private var descriptions: [String: UIAttributes]?
    private var window: WindowID?
    private var owner: pid_t?
    private var inspected: pid_t?
    /// Windows named in approval contexts, in first-seen order. Their position is the window's label.
    private var seen = [WindowID]()
    /// The app and window the latest context named. A step runs only against them.
    private var bound: (pid: pid_t?, window: WindowID?)?

    init(desktop: Desktop = LiveDesktop(), ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.desktop = desktop
        self.ownPID = ownPID
    }

    private func failure(_ message: String) -> ActionResult { ActionResult(message, failed: true) }

    private func forget() {
        descriptions = nil
        desktop.forget()
    }

    func context(for action: Action) -> String {
        guard let app = desktop.front else {
            // Approved with no app in front: an app that appears later was never approved.
            if action.requiresForeground { bound = (nil, nil) }
            return "No foreground app"
        }
        var target = "\(app.name) (\(app.pid))"
        if action.requiresForeground {
            // Naming the window binds approval to it: AgentLoop stops when the context changes during approval.
            let window = desktop.window(of: app.pid)
            bound = (app.pid, window)
            if let window {
                if !seen.contains(window) { seen.append(window) }
                target += " window \(seen.firstIndex(of: window)! + 1)"
            } else {
                target += " (no window)"
            }
        }
        switch action {
        case .press(let id), .setValue(let id, _):
            guard let info = descriptions?[id] else { return target + " unknown control" }
            return target + " " + info.role + " " + info.title + " " + String(info.value.prefix(120))
        default: return target
        }
    }

    func execute(_ action: Action) async throws -> ActionResult {
        try Task.checkCancellation()
        switch action {
        case .openFolder, .openURL, .createNote:
            forget()
            return try await WorkspaceActions.run(action)
        case .listApps:
            let apps = workspace.runningApplications.filter { $0.activationPolicy == .regular }
                .compactMap(\.localizedName).sorted()
            return ActionResult("Frontmost: \(desktop.front?.name ?? "none"). Running: " + apps.joined(separator: ", "))
        case .openApp(let name):
            forget()
            return try await open(name)
        case .runAppleScript(let script):
            forget()
            return try await ScriptRunner.run(script)
        case .wait(let ms):
            try await Task.sleep(for: .milliseconds(ms))
            return ActionResult("Waited.")
        case .screenshot:
            guard let inspected, inspected == desktop.front?.pid else {
                return failure("Inspect the current app with get_ui_tree before requesting a screenshot.")
            }
            return try await Input.capture()
        case .done: throw AgentError.invalidCall
        default: break
        }

        if action == .getUITree { inspected = desktop.front?.pid }
        guard desktop.trusted else { return failure("Accessibility required. AXIsProcessTrusted() = false.") }
        guard let pid = desktop.front?.pid, pid != ownPID else {
            return failure("Activate another app first.")
        }
        // Every read below is scoped to the app and window the step was approved for.
        let approved = desktop.window(of: pid)
        if let bound, bound.pid != pid || bound.window != approved {
            return failure("Target changed after approval.")
        }
        if case .getUITree = action {
            forget()
            guard let approved, let snapshot = await desktop.snapshot(approved, of: pid, keep: true) else {
                return failure("No accessible front window.")
            }
            try Task.checkCancellation()
            guard desktop.front?.pid == pid, desktop.window(of: pid) == approved else {
                forget()
                return failure("Focus changed during inspection.")
            }
            descriptions = snapshot.descriptions
            owner = pid
            window = approved
            return ActionResult(context(for: action) + "\n" + snapshot.text)
        }

        guard action.checksChanges else { throw AgentError.invalidCall }
        defer { forget() }
        switch action {
        case .press(let id), .setValue(let id, _):
            guard owner == pid, let window, window == approved, descriptions?[id] != nil
            else { return failure("Element changed. Inspect the UI again.") }
        default: break
        }
        var before: WindowState?
        if let approved { before = await desktop.snapshot(approved, of: pid, keep: false)?.state }
        try Task.checkCancellation()
        // The read above suspends, so focus may have moved meanwhile, even to another window of the same
        // app. Check both again right before input is sent.
        guard desktop.front?.pid == pid else { return failure("Focus changed.") }
        guard desktop.window(of: pid) == approved else { return failure("Front window changed. Inspect the UI again.") }
        if let problem = try await desktop.dispatch(action, pid: pid, window: approved, inspected: descriptions,
                                                    highlight: highlight) {
            return failure(problem)
        }
        try await desktop.settle()
        try Task.checkCancellation()
        let report: ChangeReport
        let now = desktop.window(of: pid)
        if desktop.front?.pid != pid {
            report = UIDiff.plain("Frontmost app changed; windows not compared.")
        } else if let before, let now, now == before.window {
            let after = await desktop.snapshot(now, of: pid, keep: false)?.state
            // A cancelled read is cut short. Comparing it would report elements that are still there as removed.
            try Task.checkCancellation()
            report = UIDiff.report(before, after)
        } else if before == nil, approved != nil {
            report = UIDiff.plain("Front window unreadable before the action; not compared.")
        } else {
            // Another window, or none, is in front now. Report that without reading it.
            report = UIDiff.report(before, now.map { WindowState(app: pid, window: $0, nodes: []) })
        }
        return ActionResult(report.summary, change: report)
    }

    private func open(_ name: String) async throws -> ActionResult {
        guard !name.contains("/"), !name.isEmpty else { return failure("Expected an app name.") }
        let installed = ["/System/Applications", "/System/Applications/Utilities", "/Applications",
                         "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]
            .map { URL(filePath: $0).appending(path: name + ".app") }
        let running = workspace.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }
        guard let url = running?.bundleURL ?? workspace.urlForApplication(withBundleIdentifier: name)
                ?? installed.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              url.pathExtension == "app" else { return failure("Application not found.") }
        do {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let app = try await workspace.openApplication(at: url, configuration: config)
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(100))
                if workspace.frontmostApplication?.processIdentifier == app.processIdentifier {
                    return ActionResult("Verified frontmost: " + (app.localizedName ?? name))
                }
            }
            return failure("Opened app but could not verify focus.")
        } catch {
            try Task.checkCancellation()
            return failure("Launch failed.")
        }
    }
}

/// The real desktop: NSWorkspace, Accessibility and posted input events.
@MainActor
private final class LiveDesktop: Desktop {
    private var elements = [String: AXUIElement]()

    var trusted: Bool { AXIsProcessTrusted() }

    var front: (pid: pid_t, name: String)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return (app.processIdentifier, app.localizedName ?? "App")
    }

    func window(of pid: pid_t) -> WindowID? { AXReader.window(of: pid).map(WindowID.init) }

    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot? {
        guard let element = window.element else { return nil }
        let tree = await AXReader.snapshot(WindowReference(element: element)).tree
        if keep { elements = tree.elements }
        return WindowSnapshot(tree, app: pid, window: window)
    }

    func forget() { elements.removeAll() }

    func settle() async throws { try await Task.sleep(for: .milliseconds(180)) }

    /// Still frontmost, with the window the step was approved for.
    private func unchanged(_ pid: pid_t, _ window: WindowID?) -> Bool {
        front?.pid == pid && self.window(of: pid) == window
    }

    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  highlight: @MainActor (CGPoint, String) -> Void) async throws -> String? {
        switch action {
        case .press(let id), .setValue(let id, _):
            guard let node = elements[id], inspected?[id] == AXReader.attributes(node)
            else { return "Element changed. Inspect the UI again." }
            if let point = AXReader.center(node) {
                let label = inspected?[id]?.title ?? ""
                if case .press = action {
                    highlight(point, label.isEmpty ? "Press control" : "Press " + String(label.prefix(48)))
                    try await Input.move(to: point)
                } else {
                    highlight(point, "Update field")
                }
                try Task.checkCancellation()
                guard unchanged(pid, window), inspected?[id] == AXReader.attributes(node),
                      AXReader.center(node) == point else { return "Target moved. Inspect again." }
            }
            let error: AXError
            if case .setValue(_, let value) = action {
                error = AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, value as CFString)
            } else {
                error = AXUIElementPerformAction(node, kAXPressAction as CFString)
            }
            return error == .success ? nil : "AX error \(error.rawValue)."
        case .typeText(let text):
            for scalar in text.unicodeScalars {
                try Task.checkCancellation()
                guard unchanged(pid, window),
                      Input.post(0, units: Array(String(scalar).utf16)) else { return "Typing interrupted." }
                try await Task.sleep(for: .milliseconds(5))
            }
            return nil
        case .keyCombo(let keys):
            return Input.shortcut(keys) ? nil : "Unsupported shortcut."
        case .clickAt(let x, let y):
            let point = CGPoint(x: x, y: y)
            guard CGDisplayBounds(CGMainDisplayID()).contains(point) else { return "Outside main display." }
            highlight(point, "Click here")
            try await Input.move(to: point)
            try Task.checkCancellation()
            guard unchanged(pid, window), Input.click(point) else { return "Invalid main display click." }
            return nil
        default: throw AgentError.invalidCall
        }
    }
}

@MainActor
public enum Agent {
    public static func run(goal: String, settings: Settings, apiKey: String,
                           highlight: @escaping @MainActor (CGPoint, String) -> Void = { _, _ in },
                           onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        do {
            let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey)
            let executor = MacExecutor()
            executor.highlight = highlight
            return await AgentLoop.run(planner: planner, executor: executor, settings: settings,
                                       onEvent: onEvent, confirm: confirm)
        } catch {
            onEvent(.stopped(AgentError.invalidEndpoint.localizedDescription))
            return false
        }
    }
}
