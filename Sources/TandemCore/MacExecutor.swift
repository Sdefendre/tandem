import AppKit
import ApplicationServices

@MainActor
final class MacExecutor: Executor {
    static let applicationFolders = ["/System/Applications", "/System/Applications/Utilities", "/Applications",
                                     "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]
    var highlight: @MainActor (CGPoint, String) -> Void = { _, _ in }
    private let workspace = NSWorkspace.shared
    private let cache: AXLiveCache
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
              CFEqual(window, current), let bounds = AXReader.frame(window) else { return nil }
        return WindowTarget(pid: pid, bounds: bounds, title: AXReader.read(window, kAXTitleAttribute) as? String,
                            element: window)
    }
    init(cache: AXLiveCache = .shared) { self.cache = cache }

    private func failure(_ message: String) -> ActionResult { ActionResult(message, failed: true) }

    /// Binds element IDs to the exact snapshot a local route resolved, without sending it anywhere.
    func adopt(_ snapshot: AXLiveCache.Snapshot) {
        tree = snapshot.tree
        window = snapshot.window
        owner = snapshot.pid
    }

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
        let mutates = switch action {
        case .getUITree, .listApps, .wait, .screenshot, .done: false
        default: true
        }
        defer { if mutates { cache.invalidate() } } // after the side effect and settling delay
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
            guard let inspected, inspected == front?.processIdentifier,
                  inspected != ProcessInfo.processInfo.processIdentifier else {
                return failure("Inspect the current app with get_ui_tree before requesting a screenshot.")
            }
            // Black out secrets that the app's Accessibility text places on screen, plus any subtree
            // that could not be fully read. The capture holds only this app's normal-layer windows.
            // Fail closed whenever a secret or unreadable subtree has no known position.
            guard AXIsProcessTrusted() else { return failure("Accessibility is required to redact screenshots.") }
            let app = AXUIElementCreateApplication(inspected)
            AXUIElementSetMessagingTimeout(app, 0.4)
            let focusedRead = AXReader.readStatus(app, kAXFocusedWindowAttribute)
            guard var windows = AXReader.read(app, kAXWindowsAttribute) as? [AXUIElement],
                  !windows.isEmpty, focusedRead.ok else {
                return failure("Could not read the app's windows to check the screenshot for secrets.")
            }
            if let raw = focusedRead.value, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let focused = raw as! AXUIElement
                if !windows.contains(where: { CFEqual($0, focused) }) { windows.append(focused) }
            }
            let mainDisplay = CGDisplayBounds(CGMainDisplayID())
            var boxes = [SecretRedactor.TextBox]()
            var fallbackFrames = [CGRect]()
            for (index, window) in windows.enumerated() {
                if let rect = AXReader.frame(window), !rect.intersects(mainDisplay) { continue }
                let read = await AXReader.textBoxes(WindowReference(element: window), index: index)
                try Task.checkCancellation()
                guard !read.refused else {
                    return failure("Could not read all window content with known bounds. Screenshot refused; use get_ui_tree.")
                }
                boxes += read.boxes
                fallbackFrames += read.fallbackFrames
            }
            guard let secretFrames = await SecretRedactor.coverAsync(boxes) else {
                return failure("A secret on screen has no known position. Screenshot refused.")
            }
            try Task.checkCancellation()
            return try await Input.capture(app: inspected, covering: secretFrames + fallbackFrames)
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
            let cached = await cache.snapshot(for: pid)
            let snapshot = if let cached, CFEqual(cached.window, current) { cached.tree }
                else { await AXReader.snapshot(WindowReference(element: current)).tree }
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
        case .scroll(let direction, let amount):
            guard let current else { return failure("No accessible scroll target.") }
            let sent = try await Self.scrollIfTargeted(
                frame: { AXReader.frame(current) }, pointer: { CGEvent(source: nil)?.location },
                move: { try await Input.move(to: $0) },
                matches: { point in
                    // A floating window can cover the target even inside its bounds.
                    var hit: AXUIElement?
                    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                              Float(point.y), &hit) == .success, let hit,
                          CFEqual(AXReader.element(hit, kAXWindowAttribute) ?? hit, current),
                          let focused = AXReader.element(app, kAXFocusedWindowAttribute)
                              ?? AXReader.element(app, kAXMainWindowAttribute)
                    else { return false }
                    return CFEqual(focused, current) && self.front?.processIdentifier == pid
                },
                post: { Input.scroll(direction: direction, amount: amount) })
            guard sent else { return failure("Scroll failed or target could not be verified.") }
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

    // Wheel events follow the pointer. Recheck after moving and after the AX hit test.
    static func scrollIfTargeted(frame: () -> CGRect?, pointer: () -> CGPoint?,
                                 move: (CGPoint) async throws -> Void, matches: (CGPoint) -> Bool,
                                 post: () -> Bool) async throws -> Bool {
        guard let bounds = frame(), !bounds.isEmpty, let start = pointer() else { return false }
        if !bounds.contains(start) {
            try await move(CGPoint(x: bounds.midX, y: bounds.midY))
        }
        try Task.checkCancellation()
        guard let point = pointer(), let latest = frame(), latest.contains(point),
              matches(point), pointer() == point else { return false }
        try Task.checkCancellation()
        return post()
    }

    private func open(_ name: String) async throws -> ActionResult {
        guard !name.contains("/"), !name.isEmpty else { return failure("Expected an app name.") }
        let installed = Self.applicationFolders.map { URL(filePath: $0).appending(path: name + ".app") }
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
    public static func resetLocalHistory() {
        LocalCommandRouter.shared.resetHistory()
    }

    public static func handlesLocally(_ request: String, settings: Settings) -> Bool {
        LocalLaunchRouter.permittedAction(for: request, settings: settings) != nil
    }

    public static func run(goal: String, settings: Settings, apiKey: String, context: [ConversationTurn] = [],
                           corrections: Corrections? = nil,
                           highlight: @escaping @MainActor (CGPoint, String) -> Void = { _, _ in },
                           onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        if settings.liveVision {
            do {
                let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
                let executor = MacExecutor()
                executor.highlight = highlight
                let live = LiveObservation(executor: executor, options: settings.liveOptions)
                return await AgentLoop.run(planner: planner, executor: executor, settings: settings, live: live, corrections: corrections,
                                           onEvent: onEvent, confirm: confirm)
            } catch {
                onEvent(.stopped(error.localizedDescription))
                return false
            }
        }
        return await AgentLoop.run(prepare: {
            try await prepare(goal: goal, settings: settings, apiKey: apiKey, context: context, highlight: highlight, onEvent: onEvent)
        }, settings: settings, corrections: corrections, onEvent: onEvent, confirm: confirm)
    }

    private static func prepare(goal: String, settings: Settings, apiKey: String, context: [ConversationTurn],
                                highlight: @escaping @MainActor (CGPoint, String) -> Void,
                                onEvent: @escaping Trail) async throws -> (any Planner, any Executor) {
        if let action = LocalCommandRouter.shared.routeLaunch(goal, settings: settings) {
            return (LocalFastPathPlanner(action), MacExecutor())
        }
        if let route = await LocalCommandRouter.shared.route(goal, settings: settings) {
            let executor = MacExecutor()
            executor.highlight = highlight
            if let window = route.window { executor.adopt(window) }
            return (LocalFastPathPlanner(route.action), executor)
        }
        try Task.checkCancellation()
        do {
            let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
            let executor = MacExecutor()
            executor.highlight = highlight
            return (planner, executor)
        } catch {
            throw AgentError.invalidEndpoint
        }
    }
}
