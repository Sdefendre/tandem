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
        state = WindowState(app: app, window: window, nodes: tree.masked, incomplete: tree.incomplete)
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
    /// Only read geometry if the retained control still matches the approved inspection.
    func frame(of id: String, matching info: UIAttributes) -> CGRect?
    /// Sends the action to `pid`. Returns a failure message, or nil once the action is dispatched.
    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  highlight: @MainActor (CGPoint, String) -> Void) async throws -> String?
    /// Gives the app time to react before the second read.
    func settle() async throws
}

@MainActor
final class MacExecutor: Executor {
    static let applicationFolders = ["/System/Applications", "/System/Applications/Utilities", "/Applications",
                                     "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]
    /// A display name may differ from an application's on-disk bundle name. Keep this
    /// narrow so arbitrary `open_app` calls still use the ordinary name and path lookup.
    private static let applicationBundleIdentifiers = [
        "Voice Memos": "com.apple.VoiceMemos"
    ]
    var inspectedWindow: WindowTarget? {
        guard AXIsProcessTrusted(), let pid = owner, inspected == pid, desktop.front?.pid == pid,
              let window = window?.element else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let current = AXReader.element(app, kAXFocusedWindowAttribute) ?? AXReader.element(app, kAXMainWindowAttribute),
              CFEqual(window, current), let bounds = AXReader.frame(window) else { return nil }
        return WindowTarget(pid: pid, bounds: bounds, title: AXReader.read(window, kAXTitleAttribute) as? String,
                            element: window)
    }
    func adopt(_ snapshot: AXLiveCache.Snapshot) {
        guard let live = desktop as? LiveDesktop else { return }
        live.adopt(snapshot.tree.elements)
        descriptions = snapshot.tree.descriptions
        window = WindowID(snapshot.window)
        owner = snapshot.pid
    }

    var highlight: @MainActor (CGPoint, String) -> Void = { _, _ in }
    var renderAnnotations: @MainActor ([Annotation]) -> Bool = { $0.isEmpty }
    private var annotations = AnnotationStore()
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
        case .press(let id), .setValue(let id, _), .highlight(let id):
            guard let info = descriptions?[id] else { return target + " unknown control" }
            return target + " " + info.role + " " + info.title + " " + String(info.value.prefix(120))
        default: return target
        }
    }

    private func annotationFrame(_ id: String) throws -> CGRect {
        try Task.checkCancellation()
        guard desktop.trusted, let pid = inspected, pid != ownPID, owner == pid,
              let window, let info = descriptions?[id],
              desktop.front?.pid == pid, desktop.window(of: pid) == window,
              let frame = desktop.frame(of: id, matching: info),
              desktop.front?.pid == pid, desktop.window(of: pid) == window else {
            throw Tool.InvalidValue("Element changed. Inspect the UI again with get_ui_tree.")
        }
        try Annotation.circle(frame).validate()
        return frame
    }

    func execute(_ action: Action) async throws -> ActionResult {
        try Task.checkCancellation()
        let mutates = switch action {
        case .getUITree, .listApps, .wait, .screenshot, .annotate, .clearAnnotations, .done: false
        default: true
        }
        defer { if mutates { AXLiveCache.shared.invalidate() } } // after the side effect and settling delay
        switch action {
        case .clearAnnotations:
            annotations.clear()
            _ = renderAnnotations([])
            return ActionResult("Annotations cleared.")
        case .annotate(let requests, let replace):
            do {
                let displays = action.requiresForeground ? AnnotationOverlay.displays() : []
                let batch = try requests.map { try $0.resolve(in: displays, frame: annotationFrame) }
                var next = annotations
                try next.add(batch, replace: replace)
                try Task.checkCancellation()
                guard renderAnnotations(next.marks) else { return failure("Check the annotation targets and displays.") }
                annotations = next
                let count = annotations.marks.count
                return ActionResult("Showing \(count) \(count == 1 ? "mark" : "marks") until cleared or the session ends.")
            } catch let error as Tool.InvalidValue {
                return failure(error.message)
            }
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
            guard let inspected, inspected != ownPID, inspected == desktop.front?.pid,
                  let window, desktop.window(of: inspected) == window else {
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

        if action == .getUITree { inspected = nil }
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
            inspected = pid
            descriptions = snapshot.descriptions
            owner = pid
            window = approved
            return ActionResult(context(for: action) + "\n" + snapshot.text)
        }

        if case .highlight(let id) = action {
            guard owner == pid, let window, window == approved, descriptions?[id] != nil else {
                return failure("Element changed. Inspect the UI again.")
            }
            if let problem = try await desktop.dispatch(action, pid: pid, window: approved,
                                                        inspected: descriptions, highlight: highlight) {
                return failure(problem)
            }
            return ActionResult("Highlighted \(id). No click or other change was made.")
        }
        if case .scroll = action {
            defer { forget() }
            if let problem = try await desktop.dispatch(action, pid: pid, window: approved,
                                                         inspected: nil, highlight: highlight) {
                return failure(problem)
            }
            try await desktop.settle()
            return ActionResult("Scroll dispatched.")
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

    static func applicationURL(named name: String) -> URL? {
        let workspace = NSWorkspace.shared
        let installed = Self.applicationFolders.map { URL(filePath: $0).appending(path: name + ".app") }
        let running = workspace.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }
        return running?.bundleURL
            ?? applicationBundleIdentifiers[name].flatMap(workspace.urlForApplication(withBundleIdentifier:))
            ?? workspace.urlForApplication(withBundleIdentifier: name)
            ?? installed.first(where: { FileManager.default.fileExists(atPath: $0.path) })
    }

    private func open(_ name: String) async throws -> ActionResult {
        guard !name.contains("/"), !name.isEmpty else { return failure("Expected an app name.") }
        guard let url = Self.applicationURL(named: name), url.pathExtension == "app" else {
            return failure("Application not found.")
        }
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

    func adopt(_ nodes: [String: AXUIElement]) { elements = nodes }
    func forget() { elements.removeAll() }

    func frame(of id: String, matching info: UIAttributes) -> CGRect? {
        guard let node = elements[id], info == AXReader.attributes(node) else { return nil }
        return AXReader.frame(node)
    }

    func settle() async throws { try await Task.sleep(for: .milliseconds(180)) }

    /// Still frontmost, with the window the step was approved for.
    private func unchanged(_ pid: pid_t, _ window: WindowID?) -> Bool {
        front?.pid == pid && self.window(of: pid) == window
    }

    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  highlight: @MainActor (CGPoint, String) -> Void) async throws -> String? {
        switch action {
        case .highlight(let id):
            guard let node = elements[id], let info = inspected?[id], info == AXReader.attributes(node),
                  let point = AXReader.center(node), unchanged(pid, window)
            else { return "Element changed. Inspect the UI again." }
            let label = info.title.isEmpty ? info.role : info.title
            highlight(point, "Here: " + String(label.prefix(48)))
            return nil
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
        case .scroll(let direction, let amount):
            guard let current = window?.element else { return "No accessible scroll target." }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            let sent = try await MacExecutor.scrollIfTargeted(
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
                    return CFEqual(focused, current) && self.front?.pid == pid
                },
                post: { Input.scroll(direction: direction, amount: amount) })
            return sent ? nil : "Scroll failed or target could not be verified."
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
        await run(goal: goal, settings: settings, providerKey: { apiKey }, context: context,
                  corrections: corrections, highlight: highlight, onEvent: onEvent, confirm: confirm)
    }

    /// A nil result blocks model fallback. An empty key is valid for a keyless provider.
    package static func run(goal: String, settings: Settings, providerKey: @escaping @MainActor () -> String?,
                            context: [ConversationTurn] = [], corrections: Corrections? = nil,
                            highlight: @escaping @MainActor (CGPoint, String) -> Void = { _, _ in },
                            overlay: AnnotationOverlay = AnnotationOverlay(),
                            onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        let executor = MacExecutor()
        executor.highlight = highlight
        executor.renderAnnotations = overlay.render
        defer { overlay.clear() }
        if settings.liveVision {
            do {
                guard let apiKey = providerKey() else { throw AgentError.providerSetup }
                let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
                let live = LiveObservation(executor: executor, options: settings.liveOptions)
                return await AgentLoop.run(planner: planner, executor: executor, settings: settings, live: live, corrections: corrections,
                                           onEvent: onEvent, confirm: confirm)
            } catch {
                onEvent(.stopped(error.localizedDescription))
                return false
            }
        }
        return await AgentLoop.run(prepare: {
            try await prepare(goal: goal, settings: settings, providerKey: providerKey,
                              context: context, executor: executor, onEvent: onEvent)
        }, settings: settings, corrections: corrections, onEvent: onEvent, confirm: confirm)
    }

    private static func prepare(goal: String, settings: Settings, providerKey: @MainActor () -> String?,
                                context: [ConversationTurn], executor: MacExecutor,
                                onEvent: @escaping Trail) async throws -> (any Planner, any Executor) {
        if let action = LocalCommandRouter.shared.routeLaunch(goal, settings: settings) {
            return (LocalFastPathPlanner(action), executor)
        }
        if let route = await LocalCommandRouter.shared.route(goal, settings: settings) {
            if let window = route.window { executor.adopt(window) }
            return (LocalFastPathPlanner(route.action), executor)
        }
        try Task.checkCancellation()
        guard let apiKey = providerKey() else { throw AgentError.providerSetup }
        do {
            let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
            return (planner, executor)
        } catch {
            throw AgentError.invalidEndpoint
        }
    }
}
