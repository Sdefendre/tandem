import AppKit
import ApplicationServices

/// What one read of a window produced.
struct WindowSnapshot {
    var text: String
    var descriptions: [String: UIAttributes]
    var state: WindowState
    var selection: FocusedSelection

    init<Node>(_ tree: UITree<Node>, app: pid_t, window: WindowID, selection: FocusedSelection = .unavailable) {
        text = tree.text
        descriptions = tree.descriptions
        state = WindowState(app: app, window: window, nodes: tree.masked, incomplete: tree.incomplete)
        self.selection = selection
    }
}

enum FocusLookup {
    case retained(String)
    case other
    case unavailable
}

/// A nonactivating panel can own the keyboard even when the reviewed app is frontmost.
@MainActor
package protocol KeyboardPanel: AnyObject {
    var allowsKey: Bool { get set }
    var isKeyWindow: Bool { get }
    func releaseKeyboard(to pid: pid_t)
}

/// MacExecutor's boundary with macOS: the front app and window, Accessibility reads, and input events.
/// Tests substitute a desktop that reacts to the dispatched action.
@MainActor protocol Desktop: AnyObject {
    var trusted: Bool { get }
    var front: (pid: pid_t, name: String)? { get }
    func openApplication(_ name: String, selectedApplication: URL?) async throws -> ActionResult
    /// The focused or main window of `pid`.
    func window(of pid: pid_t) -> WindowID?
    /// Reads `window`, which belongs to `pid`, whatever is frontmost meanwhile. With `keep`, the element
    /// references replace those `dispatch` can act on.
    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot?
    /// Look up the live focus among the controls retained for the inspected window.
    func focus(of pid: pid_t) -> FocusLookup
    func reportsFocus(_ id: String, in window: WindowID) -> Bool
    /// Drops kept element references.
    func forget()
    /// Only read geometry if the retained control still matches the approved inspection.
    func frame(of id: String, matching info: UIAttributes) -> CGRect?
    /// Sends the action to `pid`. Returns a failure message, or nil once the action is dispatched.
    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  reviewedFocus: String?, highlight: @MainActor (CGPoint, String) -> Void) async throws -> String?
    /// Position of the element verified under the pointer for the last scroll.
    var scrollFrame: CGRect? { get }
    var now: ContinuousClock.Instant { get }
    func sleep(until deadline: ContinuousClock.Instant) async throws
}

private extension Desktop {
    func focusedID(of pid: pid_t, in window: WindowID, rechecking reviewed: String?) -> String? {
        switch focus(of: pid) {
        case .retained(let id): return id
        case .other: return nil
        case .unavailable:
            // Only the original AX object can corroborate a failed app lookup.
            // Never override a conflicting focus result or match a lookalike.
            guard let reviewed, reportsFocus(reviewed, in: window) else { return nil }
            return reviewed
        }
    }
}

/// Retain a fingerprint of the window contents and numeric selection, never the window tree.
private struct ActionLoopGuard {
    private struct Attempt: Equatable {
        let action: Action
        let pid: pid_t
        let window: WindowID
        let nodes: Int
        let selection: FocusedSelection
    }

    private let attempt: Attempt
    private let priorUnchanged: Int
    var refuses: Bool { priorUnchanged >= 2 }

    init?(_ action: Action, before: WindowSnapshot?, previous: Self?) {
        guard let before, !before.state.incomplete, before.selection != .unavailable else { return nil }
        let state = before.state
        attempt = Attempt(action: action, pid: state.app, window: state.window,
                          nodes: state.nodes.hashValue, selection: before.selection)
        if let previous, previous.attempt == attempt {
            priorUnchanged = previous.priorUnchanged + 1
        } else {
            priorUnchanged = 0
        }
    }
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
        guard let current = AXReader.window(of: pid),
              CFEqual(window, current), let bounds = AXReader.frame(window) else { return nil }
        return WindowTarget(pid: pid, bounds: bounds, title: AXReader.read(window, kAXTitleAttribute) as? String,
                            element: window)
    }
    func adopt(_ snapshot: AXLiveCache.Snapshot) {
        guard let live = desktop as? LiveDesktop else { return }
        invalidateInspection()
        live.adopt(snapshot.tree.elements)
        descriptions = snapshot.tree.descriptions
        window = WindowID(snapshot.window)
        owner = snapshot.pid
    }

    var highlight: @MainActor (CGPoint, String) -> Void = { _, _ in }
    weak var keyboardPanel: (any KeyboardPanel)?
    var renderAnnotations: @MainActor ([Annotation]) -> Bool = { $0.isEmpty }
    private var annotations = AnnotationStore()
    private let workspace = NSWorkspace.shared
    private let desktop: Desktop
    private let ownPID: pid_t
    private var loopGuard: ActionLoopGuard?
    private var descriptions: [String: UIAttributes]?
    private var window: WindowID?
    private var owner: pid_t?
    private var inspected: pid_t?
    // An approval for the new front window cannot make old screen points current.
    private var needsReinspection = true
    /// Windows named in approval contexts, in first-seen order. Their position is the window's label.
    private var seen = [WindowID]()
    /// The app and window the latest context named. A step runs only against them.
    private var reviewedFocus: String?
    private var bound: (pid: pid_t?, window: WindowID?)?

    init(desktop: Desktop = LiveDesktop(), ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.desktop = desktop
        self.ownPID = ownPID
    }

    private func failure(_ message: String) -> ActionResult { ActionResult(message, failed: true) }

    func resetLoopGuard() { loopGuard = nil }

    private func forget() {
        needsReinspection = true
        reviewedFocus = nil
        descriptions = nil
        desktop.forget()
    }

    func invalidateInspection() {
        forget()
        owner = nil
        window = nil
        inspected = nil
    }

    /// context(for:) first revalidates the inspected window. Check before
    /// review and again at execution, since a review can suspend.
    func inspectionFailure(for action: Action) -> ActionResult? {
        guard case .clickAt = action, needsReinspection else { return nil }
        return failure("Inspect the current window with get_ui_tree before clicking.")
    }

    private func checkInspection(pid: pid_t, current: WindowID?) {
        if let owner, owner != pid || window != current { invalidateInspection() }
    }

    var chooseTarget: ChooseTarget?

    func reviewTitle(for action: Action) -> String? {
        guard case .press(let id) = action, let app = desktop.front, owner == app.pid,
              let window, desktop.window(of: app.pid) == window, let info = descriptions?[id] else { return nil }
        let title = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return SecretRedactor.redact(title.isEmpty ? info.value : title)
    }

    /// A planner can propose a specific ID even when the user's label wasn't unique.
    func resolvePress(_ action: Action) async throws -> Action {
        let id: String
        let value: String?
        switch action {
        case .press(let key): id = key; value = nil
        case .setValue(let key, let text): id = key; value = text
        default: return action
        }
        guard let chooseTarget, let descriptions,
              let info = descriptions[id], let app = desktop.front, app.pid == owner,
              let window, desktop.window(of: app.pid) == window else { return action }
        // A field's current contents are not its name. Preserve the proposed
        // value and only offer equally named controls of the same role.
        if value != nil && info.title.isEmpty { return action }
        let hits = LocalCommandRouter.candidates(info.title.isEmpty ? info.value : info.title,
            in: descriptions, exactRole: value == nil ? nil : info.role, allowPrefix: false)
        guard hits.count > 1, hits.contains(where: { $0.id == id }) else { return action }
        let choices = LocalCommandRouter.choices(for: hits, app: app.name) { key in
            guard let item = descriptions[key] else { return nil }
            return desktop.frame(of: key, matching: item)?.origin
        }
        guard let chosen = await chooseTarget(choices), choices.contains(where: { $0.id == chosen })
        else { throw CancellationError() }
        try Task.checkCancellation()
        guard desktop.front?.pid == app.pid, desktop.window(of: app.pid) == window else {
            throw AgentError.windowChanged
        }
        return value.map { .setValue(id: chosen, value: $0) } ?? .press(chosen)
    }

    func context(for action: Action) -> String {
        let previousFocus = reviewedFocus
        reviewedFocus = nil
        guard let app = desktop.front else {
            // Approved with no app in front: an app that appears later was never approved.
            if action.requiresForeground {
                bound = (nil, nil)
                if owner != nil { invalidateInspection() }
            }
            return "No foreground app"
        }
        var target = "\(app.name) (\(app.pid))"
        if action.requiresForeground {
            // Naming the window binds approval to it: AgentLoop stops when the context changes during approval.
            let window = desktop.window(of: app.pid)
            checkInspection(pid: app.pid, current: window)
            bound = (app.pid, window)
            if let window {
                if !seen.contains(window) { seen.append(window) }
                target += " window \(seen.firstIndex(of: window)! + 1)"
            } else {
                target += " (no window)"
            }
        }
        switch action {
        case .press(let id), .setValue(let id, _), .highlight(let id), .scroll(_, _, let id?):
            guard owner == app.pid, let window, window == bound?.window,
                  let info = descriptions?[id] else { return target + " unknown control" }
            return target + " " + info.role + " " + info.title + " " + String(info.value.prefix(120))
        case .typeText, .keyCombo:
            if owner == app.pid, let window, window == bound?.window,
               let id = desktop.focusedID(of: app.pid, in: window, rechecking: previousFocus),
               let field = descriptions?[id] {
                reviewedFocus = id
                return target + " " + field.role + " " + field.title + " (" + id + ")"
            }
            return target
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
        // A different action, failure or interruption breaks the streak by default.
        let previous = loopGuard
        loopGuard = nil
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
            guard !name.contains("/"), !name.isEmpty else { return failure("Expected an app name.") }
            if let selected = selectedApplication {
                let url = selected.url
                guard url.resolvingSymlinksInPath() == url, let bundle = Bundle(url: url),
                      bundle.bundleIdentifier == selected.bundleID,
                      let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
                else { return failure("The selected app changed. Choose it again in the launcher.") }
            }
            return try await desktop.openApplication(name, selectedApplication: selectedApplication?.url)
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

        if action == .getUITree { invalidateInspection() }
        guard desktop.trusted else { return failure("Accessibility required. AXIsProcessTrusted() = false.") }
        guard let pid = desktop.front?.pid, pid != ownPID else {
            return failure("Activate another app first.")
        }
        // Every read below is scoped to the app and window the step was approved for.
        let approved = desktop.window(of: pid)
        checkInspection(pid: pid, current: approved)
        if let bound, bound.pid != pid || bound.window != approved {
            return failure("Target changed after approval.")
        }
        if let problem = inspectionFailure(for: action) { return problem }
        if case .getUITree = action {
            guard let approved, let snapshot = await desktop.snapshot(approved, of: pid, keep: true) else {
                return failure("No accessible front window.")
            }
            try Task.checkCancellation()
            guard desktop.front?.pid == pid, desktop.window(of: pid) == approved else {
                forget()
                return failure("Focus changed during inspection.")
            }
            inspected = pid
            needsReinspection = false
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
                                                        inspected: descriptions, reviewedFocus: nil, highlight: highlight) {
                return failure(problem)
            }
            return ActionResult("Highlighted \(id). No click or other change was made.")
        }
        if case .scroll(_, _, let id) = action {
            defer { forget() }
            if let id {
                guard inspected == pid, owner == pid, let window, window == approved,
                      let info = descriptions?[id], info.role == kAXScrollAreaRole,
                      let frame = desktop.frame(of: id, matching: info), !frame.isEmpty,
                      desktop.front?.pid == pid, desktop.window(of: pid) == window else {
                    return failure("Scroll area changed or unavailable. Inspect the UI again with get_ui_tree.")
                }
            }
            if let problem = try await desktop.dispatch(action, pid: pid, window: approved,
                                                         inspected: id == nil ? nil : descriptions,
                                                         reviewedFocus: nil, highlight: highlight) {
                return failure(problem)
            }
            let frame = desktop.scrollFrame
            try await settle(pid: pid, window: approved) { desktop.scrollFrame != frame }
            return ActionResult("Scroll dispatched.")
        }
        guard action.checksChanges else { throw AgentError.invalidCall }
        defer { forget() }
        // Lock out new clicks in the steering field across every suspension,
        // including the gaps between Unicode scalars. Keep review interactive.
        let panel: (any KeyboardPanel)?
        switch action {
        case .press(let id), .setValue(let id, _):
            guard owner == pid, let window, window == approved, descriptions?[id] != nil
            else { return failure("Element changed. Inspect the UI again.") }
            panel = nil
        case .typeText, .keyCombo: panel = keyboardPanel
        default: panel = nil
        }
        let wasAllowed = panel?.allowsKey
        defer { if let wasAllowed { panel?.allowsKey = wasAllowed } }
        if let panel {
            panel.allowsKey = false
            if panel.isKeyWindow {
                panel.releaseKeyboard(to: pid)
                try await desktop.sleep(until: desktop.now + .milliseconds(80))
            }
        }
        var baseline: WindowSnapshot?
        if let approved { baseline = await desktop.snapshot(approved, of: pid, keep: false) }
        try Task.checkCancellation()
        var attempt = ActionLoopGuard(action, before: baseline, previous: previous)
        let before = baseline?.state
        // The read above suspends, so focus may have moved meanwhile, even to another window of the same
        // app. Check both again right before input is sent.
        guard desktop.front?.pid == pid else {
            invalidateInspection()
            return failure("Focus changed.")
        }
        guard desktop.window(of: pid) == approved else {
            invalidateInspection()
            return failure("Front window changed. Inspect the UI again.")
        }
        // AgentLoop and ToolHost have already reviewed the action and bound its target.
        // The baseline read can suspend after approval, even within the same window.
        if let reviewedFocus {
            guard let approved, desktop.focusedID(of: pid, in: approved, rechecking: reviewedFocus) == reviewedFocus
            else { return failure("Could not verify the approved control still has focus.") }
        }
        if attempt?.refuses == true {
            loopGuard = previous
            return failure("This action left the screen unchanged twice in a row. Try a different approach.")
        }
        guard panel?.isKeyWindow != true else {
            return failure("Tandem still has keyboard focus. No keys sent.")
        }
        if let problem = try await desktop.dispatch(action, pid: pid, window: approved, inspected: descriptions,
                                                    reviewedFocus: reviewedFocus, highlight: highlight) {
            return failure(problem)
        }
        // Reuse the first changed read or the last read within budget for the report.
        var after: WindowState?
        try await settle(pid: pid, window: approved) {
            guard let before else { return false }
            let snapshot = await desktop.snapshot(before.window, of: pid, keep: false)
            // Selection affects only the guard. Settling and reporting still compare WindowState.
            if snapshot?.selection != baseline?.selection { attempt = nil }
            after = snapshot?.state
            return after != before
        }
        let report: ChangeReport
        let now = desktop.window(of: pid)
        if now != approved { invalidateInspection() }
        if desktop.front?.pid != pid {
            invalidateInspection()
            report = UIDiff.plain("Frontmost app changed; windows not compared.")
        } else if let before, let now, now == before.window {
            report = UIDiff.report(before, after)
        } else if before == nil, approved != nil {
            report = UIDiff.plain("Front window unreadable before the action; not compared.")
        } else {
            // Another window, or none, is in front now. Report that without reading it.
            report = UIDiff.report(before, now.map { WindowState(app: pid, window: $0, nodes: []) })
        }
        if report.summary == UIDiff.unchanged { loopGuard = attempt }
        return ActionResult(report.summary, change: report)
    }

    private func settle(pid: pid_t, window: WindowID?, changed: () async -> Bool) async throws {
        let deadline = desktop.now + .milliseconds(180)
        func stillFront() -> Bool { desktop.front?.pid == pid && desktop.window(of: pid) == window }
        try Task.checkCancellation()
        while desktop.now < deadline, stillFront() {
            let detected = await changed()
            // A cancelled traversal is truncated and must never reach UIDiff.
            try Task.checkCancellation()
            guard !detected, stillFront() else { return }
            let now = desktop.now
            if now >= deadline { return }
            try await desktop.sleep(until: min(deadline, now + .milliseconds(25)))
            try Task.checkCancellation()
        }
    }

    // The deepest hit is often a row or a text view. A nested scroll area would
    // consume the wheel event before its parent. Bound malformed parent chains.
    static func nearestScrollArea<Node>(from hit: Node, role: (Node) -> String?, parent: (Node) -> Node?) -> Node? {
        var node = hit
        for _ in 0..<32 {
            guard let kind = role(node) else { return nil }
            if kind == kAXScrollAreaRole { return node }
            guard kind != kAXWindowRole, let next = parent(node) else { return nil }
            node = next
        }
        return nil
    }

    // Wheel events follow the pointer. Recheck after moving and after the AX hit test.
    static func scrollIfTargeted(frame: () -> CGRect?, pane: (() -> CGRect?)? = nil, pointer: () -> CGPoint?,
                                 move: (CGPoint) async throws -> Void, matches: (CGPoint) -> Bool,
                                 post: () -> Bool) async throws -> Bool {
        guard let geometry = ScrollGeometry(visible: frame(), pane: pane), let start = pointer(),
              let point = geometry.destination(from: start, matches: matches) else { return false }
        try Task.checkCancellation()
        try Input.checkPointer(expected: start, actual: pointer())
        if point != start { try await move(point) }
        try Task.checkCancellation()
        guard let latest = pointer(), let current = ScrollGeometry(visible: frame(), pane: pane),
              current.bounds.contains(latest), matches(latest), pointer() == latest else { return false }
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

    // Set only by the native launcher for a single local action. Never taken from a tool argument.
    var selectedApplication: (url: URL, bundleID: String)?
}

/// The real desktop: NSWorkspace, Accessibility and posted input events.
@MainActor
private final class LiveDesktop: Desktop {
    private var elements = [String: AXUIElement]()
    private var scrollTarget: AXUIElement?

    var trusted: Bool { AXIsProcessTrusted() }

    var front: (pid: pid_t, name: String)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return (app.processIdentifier, app.localizedName ?? "App")
    }

    func openApplication(_ name: String, selectedApplication: URL?) async throws -> ActionResult {
        func failure(_ message: String) -> ActionResult { ActionResult(message, failed: true) }
        let workspace = NSWorkspace.shared
        guard let url = selectedApplication ?? MacExecutor.applicationURL(named: name), url.pathExtension == "app" else {
            return failure("Application not found.")
        }
        do {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let previousPID = workspace.frontmostApplication?.processIdentifier
            let app = try await workspace.openApplication(at: url, configuration: config)
            if selectedApplication != nil, app.bundleURL?.resolvingSymlinksInPath() != url.resolvingSymlinksInPath() {
                return failure("macOS activated a different copy of the app.")
            }
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(100))
                if workspace.frontmostApplication?.processIdentifier == app.processIdentifier {
                    return ActionResult(frontmostApp: app.localizedName ?? name,
                                        pid: app.processIdentifier, previousPID: previousPID)
                }
            }
            return failure("Opened app but could not verify focus.")
        } catch {
            try Task.checkCancellation()
            return failure("Launch failed.")
        }
    }

    func window(of pid: pid_t) -> WindowID? { AXReader.window(of: pid).map(WindowID.init) }

    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot? {
        guard let element = window.element else { return nil }
        let snapshot = await AXReader.snapshot(WindowReference(element: element), forInspection: keep)
        if keep { elements = snapshot.tree.elements }
        return WindowSnapshot(snapshot.tree, app: pid, window: window, selection: snapshot.selection)
    }

    func focus(of pid: pid_t) -> FocusLookup {
        guard !elements.isEmpty else { return .other }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let read = AXReader.readStatus(app, kAXFocusedUIElementAttribute)
        guard read.ok else { return .unavailable }
        guard let node = read.value, CFGetTypeID(node) == AXUIElementGetTypeID(),
              let id = elements.compactMap({ CFEqual($0.value, node) ? $0.key : nil }).min()
        else { return .other }
        return .retained(id)
    }

    func reportsFocus(_ id: String, in window: WindowID) -> Bool {
        guard let node = elements[id], let parent = AXReader.element(node, kAXWindowAttribute),
              WindowID(parent) == window else { return false }
        return AXReader.read(node, kAXFocusedAttribute) as? Bool == true
    }

    func adopt(_ nodes: [String: AXUIElement]) { elements = nodes }
    func forget() {
        elements.removeAll()
        scrollTarget = nil
    }

    func frame(of id: String, matching info: UIAttributes) -> CGRect? {
        guard let node = elements[id], info == AXReader.attributes(node) else { return nil }
        return AXReader.frame(node)
    }

    var scrollFrame: CGRect? { scrollTarget.flatMap(AXReader.frame) }
    var now: ContinuousClock.Instant { .now }
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await Task.sleep(until: deadline, clock: .continuous)
    }

    /// Still frontmost, with the window the step was approved for.
    private func unchanged(_ pid: pid_t, _ window: WindowID?) -> Bool {
        front?.pid == pid && self.window(of: pid) == window
    }

    private let targets = PointerTargets<AXUIElement>(
        role: { AXReader.read($0, kAXRoleAttribute) as? String },
        parent: { AXReader.element($0, kAXParentAttribute) },
        window: { AXReader.element($0, kAXWindowAttribute) },
        same: { CFEqual($0, $1) })

    // Query system-wide so a covering window cannot be mistaken for our target.
    private func hit(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                  Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  reviewedFocus: String?, highlight: @MainActor (CGPoint, String) -> Void) async throws -> String? {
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
            for (index, scalar) in text.unicodeScalars.enumerated() {
                try Task.checkCancellation()
                // The first scalar was checked immediately before dispatch. Each
                // subsequent scalar follows a suspension where focus can move.
                if index > 0, let reviewedFocus {
                    guard let window, focusedID(of: pid, in: window, rechecking: reviewedFocus) == reviewedFocus
                    else { return "Typing interrupted." }
                }
                guard unchanged(pid, window),
                      Input.post(0, units: Array(String(scalar).utf16)) else { return "Typing interrupted." }
                try await Task.sleep(for: .milliseconds(5))
            }
            return nil
        case .keyCombo(let keys):
            guard unchanged(pid, window) else { return "Shortcut interrupted." }
            return Input.shortcut(keys) ? nil : "Unsupported shortcut."
        case .scroll(let direction, let amount, let id):
            guard let current = window?.element else { return "No accessible scroll target." }
            var pane: (() -> CGRect?)?
            if let id {
                guard let info = inspected?[id], let node = elements[id] else { return "Scroll area unavailable." }
                pane = {
                    guard self.targets.belongs(node, to: current) else { return nil }
                    return self.frame(of: id, matching: info)
                }
            }
            let sent = try await MacExecutor.scrollIfTargeted(
                frame: { AXReader.frame(current) }, pane: pane, pointer: { CGEvent(source: nil)?.location },
                move: { try await Input.move(to: $0) },
                matches: { point in
                    guard let hit = self.hit(at: point) else { return false }
                    if let id {
                        guard let target = elements[id], targets.matches(hit, region: target, in: current),
                              pane?()?.contains(point) == true else { return false }
                    } else if !targets.belongs(hit, to: current) { return false }
                    guard unchanged(pid, window) else { return false }
                    self.scrollTarget = hit
                    return true
                },
                post: { Input.scroll(direction: direction, amount: amount) })
            return sent ? nil : "Scroll failed or target could not be verified."
        case .clickAt(let x, let y):
            let point = CGPoint(x: x, y: y)
            guard CGDisplayBounds(CGMainDisplayID()).contains(point) else { return "Outside main display." }
            guard let current = window?.element, let first = hit(at: point),
                  let region = targets.region(first, in: current) else {
                return "Click is outside the approved window. Inspect the UI again."
            }
            highlight(point, "Click here")
            try await Input.move(to: point)
            try Task.checkCancellation()
            guard let latest = hit(at: point), targets.matches(latest, region: region, in: current),
                  unchanged(pid, window) else {
                return "Click target changed. Inspect the UI again."
            }
            try Input.checkPointer(expected: point, actual: CGEvent(source: nil)?.location)
            try Task.checkCancellation()
            guard Input.click(point) else { return "Invalid main display click." }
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

    /// Only the native panel supplies a pinned bundle or a standard folder. No provider fallback.
    package static func launch(_ action: Action, bundle: URL? = nil, settings: Settings,
                               onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        let executor = MacExecutor()
        switch action {
        case .openApp:
            guard let bundle, let id = Bundle(url: bundle)?.bundleIdentifier else { return false }
            executor.selectedApplication = (bundle, id)
        case .openFolder where bundle == nil: break
        default: return false
        }
        let success = await AgentLoop.run(planner: LocalFastPathPlanner(action), executor: executor,
                                          settings: settings, onEvent: onEvent, confirm: confirm)
        if success, case .openApp(let name) = action, let selected = executor.selectedApplication {
            LocalCommandRouter.shared.rememberLaunch(name, url: selected.url, bundleID: selected.bundleID)
        }
        return success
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
                            context: [ConversationTurn] = [], corrections: Corrections? = nil, pointer: PointerContext? = nil,
                            speculativePlan: SpeculativePlan? = nil,
                            highlight: @escaping @MainActor (CGPoint, String) -> Void = { _, _ in },
                            overlay: AnnotationOverlay = AnnotationOverlay(), keyboardPanel: (any KeyboardPanel)? = nil,
                            localGoal: String? = nil, choose: ChooseTarget? = nil,
                            onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        let executor = MacExecutor()
        executor.renderAnnotations = overlay.render
        executor.keyboardPanel = keyboardPanel
        executor.chooseTarget = choose
        defer { overlay.clear() }
        if settings.liveVision {
            let goal = ProviderEndpoint(settings.baseURL)?.isLoopback == true ? localGoal ?? goal : goal
            do {
                guard let apiKey = providerKey() else { throw AgentError.providerSetup }
                let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
                executor.highlight = highlight
                let live = LiveObservation(executor: executor, options: settings.liveOptions)
                return await AgentLoop.run(planner: planner, executor: executor, settings: settings, live: live,
                                           corrections: corrections, pointer: pointer, onEvent: onEvent, confirm: confirm)
            } catch {
                onEvent(.stopped(error.localizedDescription))
                return false
            }
        }
        return await AgentLoop.run(prepare: {
            let prepared = try await prepare(goal: goal, settings: settings, providerKey: providerKey,
                context: context, executor: executor, highlight: highlight, onEvent: onEvent,
                localGoal: localGoal, choose: choose, corrections: corrections)
            if let chat = prepared.0 as? ChatPlanner { chat.speculativePlan = speculativePlan }
            else { speculativePlan?.cancel() }
            return prepared
        }, settings: settings, corrections: corrections, pointer: pointer,
           onEvent: onEvent, confirm: confirm)
    }

    static func prepare(goal: String, settings: Settings, providerKey: @MainActor () -> String?,
                        context: [ConversationTurn], executor: MacExecutor = MacExecutor(),
                        highlight: @escaping @MainActor (CGPoint, String) -> Void,
                        onEvent: @escaping Trail, local: LocalCommandRouter = .shared,
                        decision: DecisionRouter? = nil, localGoal: String? = nil, choose: ChooseTarget? = nil,
                        corrections: Corrections? = nil) async throws -> (any Planner, any Executor) {
        executor.highlight = highlight
        // Corrections may reuse this executor for a different action.
        executor.selectedApplication = nil
        let localText = localGoal ?? goal
        // Local shortcuts have no conversation to revise. If one was
        // superseded, prepare the normal chat planner and fold the queue.
        if corrections?.pending.isEmpty != false {
            do {
                if let action = local.routeLaunch(localText, settings: settings) {
                    return (LocalFastPathPlanner(action), executor)
                }
                var route = try await local.route(localText, settings: settings, choose: choose)
                let matchedLocally = route != nil
                if localText == goal, !matchedLocally, ["open_app", "press", "key_combo", "scroll"].contains(where: settings.permits),
                   let phrase = await (decision ?? DecisionRouter()).phrase(for: goal, settings: settings) {
                    route = try await local.route(phrase, settings: settings, choose: choose)
                }
                if let route {
                    executor.selectedApplication = route.selectedApplication
                    if let window = route.window { executor.adopt(window) }
                    return (LocalFastPathPlanner(route.action, routedByGemini: !matchedLocally), executor)
                }
            } catch is CancellationError {
                try Task.checkCancellation()
                guard corrections?.pending.isEmpty == false else { throw CancellationError() }
            }
        }
        try Task.checkCancellation()
        // A superseded local press leaves behind the tree it read privately.
        // The model never saw those IDs and must inspect the window itself.
        executor.invalidateInspection()
        guard let apiKey = providerKey() else { throw AgentError.providerSetup }
        let providerText = ProviderEndpoint(settings.baseURL)?.isLoopback == true ? localText : goal
        do {
            let planner = try ChatPlanner(goal: providerText, settings: settings, apiKey: apiKey, context: context, onEvent: onEvent)
            return (planner, executor)
        } catch {
            throw AgentError.invalidEndpoint
        }
    }
}
