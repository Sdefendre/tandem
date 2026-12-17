import AppKit
import ApplicationServices

@MainActor
final class MacExecutor: Executor {
    var highlight: @MainActor (CGPoint, String) -> Void = { _, _ in }
    private let workspace = NSWorkspace.shared
    private var tree: UITree<AXUIElement>?
    private var window: AXUIElement?
    private var owner: pid_t?
    private var inspected: pid_t?
    private var front: NSRunningApplication? { workspace.frontmostApplication }

    var inspectedWindow: WindowTarget? {
        guard AXIsProcessTrusted(), let pid = owner, inspected == pid, front?.processIdentifier == pid,
              let window else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let current = AXReader.element(app, kAXFocusedWindowAttribute) ?? AXReader.element(app, kAXMainWindowAttribute),
              CFEqual(window, current), let bounds = AXReader.bounds(window) else { return nil }
        return WindowTarget(pid: pid, bounds: bounds, title: AXReader.read(window, kAXTitleAttribute) as? String,
                            element: window)
    }

    private func failure(_ message: String) -> ActionResult { ActionResult(message, failed: true) }

    func context(for action: Action) -> String {
        guard let app = front else { return "No foreground app" }
        let target = "\(app.localizedName ?? "App") (\(app.processIdentifier))"
        switch action {
        case .press(let id), .setValue(let id, _), .highlight(let id):
            guard let info = tree?.descriptions[id] else { return target + " unknown control" }
            return target + " " + info.role + " " + info.title + " " + String(info.value.prefix(120))
        default: return target
        }
    }

    func execute(_ action: Action) async throws -> ActionResult {
        try Task.checkCancellation()
        switch action {
        case .openFolder, .openURL, .createNote:
            tree = nil
            return try await WorkspaceActions.run(action)
        case .listApps:
            let apps = workspace.runningApplications.filter { $0.activationPolicy == .regular }
                .compactMap(\.localizedName).sorted()
            return ActionResult("Frontmost: \(front?.localizedName ?? "none"). Running: " + apps.joined(separator: ", "))
        case .openApp(let name):
            tree = nil
            return try await open(name)
        case .runAppleScript(let script):
            tree = nil
            return try await ScriptRunner.run(script)
        case .wait(let ms):
            try await Task.sleep(for: .milliseconds(ms))
            return ActionResult("Waited.")
        case .screenshot:
            guard let inspected, inspected == front?.processIdentifier else {
                return failure("Inspect the current app with get_ui_tree before requesting a screenshot.")
            }
            return try await Input.capture()
        case .done: throw AgentError.invalidCall
        default: break
        }

        if action == .getUITree { inspected = front?.processIdentifier }
        guard AXIsProcessTrusted() else { return failure("Accessibility required. AXIsProcessTrusted() = false.") }
        guard let pid = front?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier else {
            return failure("Activate another app first.")
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let current = AXReader.element(app, kAXFocusedWindowAttribute) ?? AXReader.element(app, kAXMainWindowAttribute)
        if case .getUITree = action {
            tree = nil
            guard let current else { return failure("No accessible front window.") }
            let snapshot = await AXReader.snapshot(WindowReference(element: current)).tree
            try Task.checkCancellation()
            guard front?.processIdentifier == pid else { return failure("Focus changed during inspection.") }
            tree = snapshot
            owner = pid
            window = current
            return ActionResult(context(for: action) + "\n" + snapshot.text)
        }

        // Guidance is intentionally non-mutating and preserves the verified snapshot.
        // A later action still rechecks the target before doing anything.
        if case .highlight = action {
            guard owner == pid, let current, let window, CFEqual(window, current),
                  let node = tree?.elements[highlightID(action)],
                  let info = tree?.descriptions[highlightID(action)],
                  info == AXReader.attributes(node), let point = AXReader.center(node)
            else { return failure("Element changed. Inspect the UI again.") }
            let label = info.title.isEmpty ? info.role : info.title
            highlight(point, "Here: " + String(label.prefix(48)))
            return ActionResult("Highlighted \(highlightID(action)). No click or other change was made.")
        }
        defer { tree = nil }
        try Task.checkCancellation()
        guard front?.processIdentifier == pid else { return failure("Focus changed.") }
        switch action {
        case .press(let id), .setValue(let id, _):
            guard owner == pid, let current, let window, CFEqual(window, current),
                  let node = tree?.elements[id], tree?.descriptions[id] == AXReader.attributes(node)
            else { return failure("Element changed. Inspect the UI again.") }
            if let point = AXReader.center(node) {
                let label = tree?.descriptions[id]?.title ?? ""
                if case .press = action {
                    highlight(point, label.isEmpty ? "Press control" : "Press " + String(label.prefix(48)))
                    try await Input.move(to: point)
                } else {
                    highlight(point, "Update field")
                }
                try Task.checkCancellation()
                guard front?.processIdentifier == pid, tree?.descriptions[id] == AXReader.attributes(node),
                      AXReader.center(node) == point else { return failure("Target moved. Inspect again.") }
            }
            let error: AXError
            if case .setValue(_, let value) = action {
                error = AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, value as CFString)
            } else {
                error = AXUIElementPerformAction(node, kAXPressAction as CFString)
            }
            if error != .success { return failure("AX error \(error.rawValue).") }
        case .typeText(let text):
            for scalar in text.unicodeScalars {
                try Task.checkCancellation()
                guard front?.processIdentifier == pid,
                      Input.post(0, units: Array(String(scalar).utf16)) else { return failure("Typing interrupted.") }
                try await Task.sleep(for: .milliseconds(5))
            }
        case .keyCombo(let keys):
            guard Input.shortcut(keys) else { return failure("Unsupported shortcut.") }
        case .clickAt(let x, let y):
            let point = CGPoint(x: x, y: y)
            guard CGDisplayBounds(CGMainDisplayID()).contains(point) else { return failure("Outside main display.") }
            highlight(point, "Click here")
            try await Input.move(to: point)
            try Task.checkCancellation()
            guard front?.processIdentifier == pid, Input.click(point) else {
                return failure("Invalid main display click.")
            }
        default: throw AgentError.invalidCall
        }
        try await Task.sleep(for: .milliseconds(180))
        return ActionResult("Action dispatched. Inspect the UI to verify.")
    }

    private func highlightID(_ action: Action) -> String {
        guard case .highlight(let id) = action else { return "" }
        return id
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
                if front?.processIdentifier == app.processIdentifier {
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

@MainActor
public enum Agent {
    public static func handlesLocally(_ request: String, settings: Settings) -> Bool {
        LocalLaunchRouter.permittedAction(for: request, settings: settings) != nil
    }

    public static func run(goal: String, settings: Settings, apiKey: String, context: [ConversationTurn] = [],
                           corrections: Corrections? = nil,
                           highlight: @escaping @MainActor (CGPoint, String) -> Void = { _, _ in },
                           onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        do {
            let executor = MacExecutor()
            executor.highlight = highlight
            // Keep this ahead of provider setup so an exact, local app-launch request
            // remains useful when a remote provider is unavailable. Guide and other
            // restricted profiles cannot take this route because open_app is denied.
            if let action = LocalLaunchRouter.permittedAction(for: goal, settings: settings) {
                return await AgentLoop.run(planner: LocalLaunchPlanner(action: action), executor: executor,
                                           settings: settings, onEvent: onEvent, confirm: confirm)
            }
            let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context)
            let live = settings.liveVision ? LiveObservation(executor: executor, options: settings.liveOptions) : nil
            return await AgentLoop.run(planner: planner, executor: executor, settings: settings, live: live,
                                       corrections: corrections, onEvent: onEvent, confirm: confirm)
        } catch {
            onEvent(.stopped(((error as? AgentError) ?? .invalidEndpoint).localizedDescription))
            return false
        }
    }
}
