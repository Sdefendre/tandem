import AppKit
import Observation
import TandemCore

/// SwiftUI also exports a `Settings` type.
typealias AgentSettings = TandemCore.Settings

struct TrailEntry: Identifiable {
    enum Kind { case goal, assistant, call, approval, success, failure, finished, stopped, info }
    let id = UUID()
    let kind: Kind
    let title: String
    var detail = ""
}

struct PendingApproval: Identifiable {
    let id = UUID()
    let action: Action
    let reason: String
    /// Approve stays inert until then, so clicks queued before the card appeared can't land on it.
    let unlocksAt = ProcessInfo.processInfo.systemUptime + 0.8
}

@MainActor @Observable
final class AppModel {
    private(set) var settings: AgentSettings
    private(set) var hotKey: HotKeySpec
    var guideOnly = false {
        didSet { if oldValue != guideOnly { Agent.resetLocalHistory() } }
    }
    var runAfterSpeaking: Bool {
        didSet { defaults.set(runAfterSpeaking, forKey: Keys.runAfterSpeaking) }
    }
    private let defaults: UserDefaults

    var runSettings: AgentSettings {
        var profile = settings
        if guideOnly || profile.liveVision {
            let readOnly: Set<String> = ["get_ui_tree", "highlight", "list_apps", "wait", "screenshot"]
            profile.allowedTools = profile.allowedTools?.intersection(readOnly) ?? readOnly
            profile.instructions += "\nGuide mode. Explain and point to controls in the current app. Never perform a change."
        }
        return profile
    }

    var goal = ""
    var notice: String?
    var hotKeyError: String?
    private(set) var trail: [TrailEntry] = []
    private(set) var isRunning = false
    private(set) var acting = false
    private(set) var isStopping = false
    private(set) var pending: PendingApproval?
    private(set) var isListening = false
    private(set) var isRecordingHotKey = false
    private(set) var targetName: String?
    private(set) var focusRequest = 0
    /// Shown after an explicit stop-to-edit request. It reminds the user that cancellation
    /// cannot undo a completed input and that the edited draft still needs a fresh submit.
    private(set) var revisionContext: String?

    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var target: NSRunningApplication?
    @ObservationIgnored private var transcriber: (any SpeechTranscriber)?
    @ObservationIgnored private var lastEscape: TimeInterval = 0
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var recorder: Any?
    @ObservationIgnored private var panelStorage: FloatingPanel?
    @ObservationIgnored private var conversations: [ConversationScope: [ConversationTurn]] = [:]
    @ObservationIgnored private var activeRequest = ""
    @ObservationIgnored private var activeScope: ConversationScope?
    @ObservationIgnored private var reviseAfterStopping = false
    private let windows = WindowHost()

    private enum Keys {
        static let runAfterSpeaking = "runAfterSpeaking"
        static let settings = "settings"
        static let hotKey = "hotKey"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        runAfterSpeaking = defaults.object(forKey: Keys.runAfterSpeaking) as? Bool ?? true
        settings = defaults.data(forKey: Keys.settings)
            .flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) } ?? AgentSettings()
        hotKey = defaults.data(forKey: Keys.hotKey)
            .flatMap { try? JSONDecoder().decode(HotKeySpec.self, from: $0) } ?? HotKeySpec()
    }

    var panel: FloatingPanel {
        if let panelStorage { return panelStorage }
        let created = FloatingPanel(rootView: PanelView(model: self))
        panelStorage = created
        return created
    }

    func launch() {
        NSApp.setActivationPolicy(.accessory)
        HotKey.onPress = { [weak self] in self?.togglePanel() }
        if !HotKey.register(hotKey) {
            hotKeyError = "\(hotKey.label) is taken by another app. Record a different shortcut."
        }
        installEscapeMonitors()
        installTakeoverMonitor()
        AXLiveCache.shared.startObserving()
        if Permission.accessibility.status != .granted { showPermissions() }
    }

    // MARK: Panel

    func togglePanel() {
        if panelStorage?.isVisible == true { hidePanel() } else { showPanel() }
    }

    func showPanel() {
        if !panel.isVisible { positionPanel() }
        if isRunning {
            panel.orderFrontRegardless() // never take keyboard focus from the target mid-task
        } else {
            captureTarget()
            panel.allowsKey = true
            panel.makeKeyAndOrderFront(nil)
            focusRequest += 1
        }
    }

    func hidePanel() {
        stopListening()
        panelStorage?.orderOut(nil)
    }

    func resizePanel(height: CGFloat) {
        guard let panel = panelStorage else { return }
        let frame = panel.frame
        panel.setFrame(CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height),
                       display: true)
    }

    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame
        else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.maxY - size.height - 8))
    }

    private func captureTarget() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(), front.bundleIdentifier != "com.apple.loginwindow" else { return }
        target = front
        targetName = front.localizedName
    }

    func showSettings() {
        windows.show("settings", title: "Tandem Settings") { SettingsView(model: self, form: SettingsForm(model: self)) }
    }
    func showPermissions() { windows.show("permissions", title: "Tandem Permissions") { PermissionsView() } }

    // MARK: Running

    func submit() {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        notice = nil
        revisionContext = nil
        stopListening()
        let settings = runSettings
        let apiKey: String
        if Agent.handlesLocally(text, settings: settings) {
            apiKey = ""
        } else {
            guard let endpoint = ProviderEndpoint(settings.baseURL) else {
                notice = "Check the provider URL in Settings."
                showSettings()
                return
            }
            do {
                // The key is looked up by the exact base URL, so a key is never sent to another endpoint.
                apiKey = try KeychainStore.read(account: endpoint.account) ?? ""
            } catch {
                notice = "Couldn't read the API key from the Keychain."
                return
            }
            guard !apiKey.isEmpty || endpoint.isLoopback else {
                notice = "No API key is saved for \(settings.baseURL). Add one in Settings."
                showSettings()
                return
            }
        }
        captureTarget()
        activeRequest = text
        activeScope = ConversationScope(settings: settings)
        goal = ""
        trail = [TrailEntry(kind: .goal, title: text, detail: targetName.map { "In \($0)" } ?? "")]
        lastEscape = 0
        isRunning = true
        isStopping = false
        panel.allowsKey = false
        runTask = Task {
            // An app launch establishes its own focus. Avoid activating the previous
            // app and waiting for it before opening the app the user asked for.
            if !Agent.handlesLocally(text, settings: settings) {
                await handFocusToTarget()
            }
            if Task.isCancelled {
                record(.stopped("Stopped before starting."))
            } else {
                _ = await Agent.run(
                    goal: text, settings: settings, apiKey: apiKey,
                    context: activeScope.flatMap { conversations[$0] } ?? [],
                    highlight: { point, title in Callout.shared.show(at: point, summary: title) },
                    onEvent: { event in self.record(event) },
                    confirm: { action, reason in await self.requestApproval(action, reason) })
            }
            runEnded()
        }
    }

    func stop() {
        guard isRunning, !isStopping else { return }
        Callout.shared.hide()
        isStopping = true
        append(.info, "Stop requested")
        resolveApproval(false)
        runTask?.cancel()
    }

    /// Cancels the current run, then returns its original request as an editable draft.
    /// It deliberately never starts another run. The user must review and submit the
    /// revised text, preserving the usual approval and execution safeguards.
    func stopAndRevise() {
        guard isRunning, !isStopping else { return }
        reviseAfterStopping = true
        stop()
    }

    /// The arrow explicitly accepts the current partial without waiting for a pause.
    func submitDictation() {
        guard isListening else { return }
        stopListening()
        submit()
    }

    /// Gives keyboard focus back to the app the user was in before the agent starts typing.
    private func handFocusToTarget() async {
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        if let app = target, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            _ = app.activate(options: [])
        } else if NSApp.isActive {
            NSApp.deactivate()
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    private func runEnded() {
        resolveApproval(false)
        runTask = nil
        acting = false
        isRunning = false
        isStopping = false
        panelStorage?.allowsKey = true
        if reviseAfterStopping {
            reviseAfterStopping = false
            goal = activeRequest
            revisionContext = "Stopped. Some actions may already have run. Edit the request, verify the target, then submit when ready."
            notice = revisionContext
            // Stopping to edit is an explicit request to reclaim the panel, so restore
            // keyboard focus only after the cancelled task has completely ended.
            showPanel()
        } else if panelStorage?.isVisible == true, !isListening {
            focusRequest += 1
        }
    }

    /// Starts a clean conversation. A running task remains the only authority that
    /// can change the desktop, so reset is intentionally unavailable until it ends.
    func resetSession() {
        guard !isRunning else { return }
        stopListening()
        conversations.removeAll()
        Agent.resetLocalHistory()
        goal = ""
        notice = nil
        trail.removeAll()
        target = nil
        targetName = nil
        activeRequest = ""
        activeScope = nil
        revisionContext = nil
        reviseAfterStopping = false
    }

    private func record(_ event: AgentEvent) {
        switch event {
        case .firstToolDispatch: break
        case .assistantText(let fragment):
            if trail.last?.kind == .assistant {
                trail[trail.count - 1].detail += fragment
            } else {
                append(.assistant, "Assistant", fragment)
            }
        case .call(let action):
            acting = true
            if action.name != "done" { append(.call, action.name, action.detail) }
        case .confirmation(let action, let reason): append(.approval, "Needs approval: \(action.name)", reason)
        case .result(let name, let status):
            acting = false
            switch status {
            case .ok: append(.success, "\(name) succeeded")
            case .failed: append(.failure, "\(name) failed")
            case .interrupted: append(.info, "\(name) interrupted", "Check the target before retrying. The action may have taken effect.")
            }
        case .finished(let summary):
            if trail.last?.kind == .assistant, trail.last?.detail == summary { trail.removeLast() }
            append(.finished, "Finished", summary)
            if let activeScope, !activeRequest.isEmpty {
                conversations[activeScope, default: []].append(ConversationTurn(request: activeRequest, report: summary))
                conversations[activeScope] = ConversationContext.bounded(conversations[activeScope] ?? [])
            }
        case .stopped(let reason): append(.stopped, "Stopped", reason)
        }
    }

    private func append(_ kind: TrailEntry.Kind, _ title: String, _ detail: String = "") {
        trail.append(TrailEntry(kind: kind, title: title, detail: detail))
        if trail.count > 400 { trail.removeFirst(trail.count - 400) }
    }

    // MARK: Approval

    /// Suspends the agent until the user decides. Cancellation, Stop or a newer request resolve it as declined.
    private func requestApproval(_ action: Action, _ reason: String) async -> Bool {
        let request = PendingApproval(action: action, reason: reason)
        let id = request.id
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                resolveApproval(false)
                self.continuation = continuation
                pending = request
                if Task.isCancelled || isStopping { resolveApproval(false) } else { showPanel() }
            }
        } onCancel: {
            Task { @MainActor in self.resolveApproval(false, id: id) }
        }
        return approved && !Task.isCancelled
    }

    /// Resumes the pending continuation exactly once. `true` comes only from `HumanOnlyButton`.
    func resolveApproval(_ approved: Bool, id: UUID? = nil) {
        guard let continuation, id == nil || id == pending?.id else { return }
        self.continuation = nil
        pending = nil
        append(approved ? .success : .info, approved ? "Approved by you" : "Not approved")
        continuation.resume(returning: approved)
    }

    // Stop before the next step if the user takes control of another app.
    // Pointer movement alone only interrupts active pointer motion.
    private func installTakeoverMonitor() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            guard !isAgentSynthetic(event), !isUserEscape(event) else { return }
            if event.type == .keyDown && event.keyCode == escapeKeyCode { return }
            MainActor.assumeIsolated {
                guard let self, self.isRunning, !self.isStopping, self.pending == nil else { return }
                self.notice = "You took control. Check the last action before continuing."
                self.stop()
            }
        }) { monitors.append(monitor) }
    }

    // MARK: Esc Esc

    private func installEscapeMonitors() {
        // Global monitors see other apps' keys (needs Accessibility); local ones see Tandem's own windows.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard isUserEscape(event) else { return }
            let time = event.timestamp
            MainActor.assumeIsolated { self?.escapePressed(at: time) }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard isUserEscape(event) else { return event }
            let time = event.timestamp, window = event.windowNumber
            let consumed = MainActor.assumeIsolated { self?.localEscape(at: time, window: window) ?? false }
            return consumed ? nil : event
        }) { monitors.append(monitor) }
    }

    private func localEscape(at time: TimeInterval, window: Int) -> Bool {
        if isRunning {
            escapePressed(at: time)
            return true
        }
        guard let panel = panelStorage, panel.isVisible, window == panel.windowNumber, pending == nil else { return false }
        hidePanel()
        return true
    }

    private func escapePressed(at time: TimeInterval) {
        if isListening { stopListening(); return }
        guard isRunning else { return }
        if time - lastEscape <= 1 {
            lastEscape = 0
            stop()
        } else {
            lastEscape = time
        }
    }

    // MARK: Dictation

    func toggleListening() {
        guard !isRunning else { return }
        if isListening { return stopListening() }
        guard Permission.microphone.status == .granted, Permission.speech.status == .granted else {
            notice = "Dictation needs Microphone and Speech Recognition access."
            showPermissions()
            return
        }
        AXLiveCache.shared.warmFrontmost()
        beginListening(with: AppleSpeechTranscriber(endOnSilence: runAfterSpeaking))
    }

    func beginListening(with source: any SpeechTranscriber) {
        guard !isRunning, !isListening else { return }
        let prefix = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let automatic = runAfterSpeaking
        transcriber = source
        isListening = true
        notice = nil
        source.onFinish = { [weak self, weak source] final in
            guard let self, let source, self.transcriber === source else { return }
            self.stopListening()
            let spoken = final.trimmingCharacters(in: .whitespacesAndNewlines)
            guard spoken.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            let command = spoken.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if automatic && ["cancel", "stop", "never mind", "nevermind"].contains(command) {
                self.goal = prefix
                return
            }
            self.goal = prefix.isEmpty ? spoken : prefix + " " + spoken
            if automatic { self.submit() }
        }
        Task { [weak self, weak source] in
            guard let self, let source, self.transcriber === source else { return }
            do {
                try await source.start(
                    onText: { [weak self, weak source] text in
                        guard let self, let source, self.transcriber === source else { return }
                        self.goal = prefix.isEmpty ? text : prefix + " " + text
                    },
                    onError: { [weak self, weak source] message in
                        guard let self, let source, self.transcriber === source else { return }
                        self.notice = message
                        self.stopListening()
                    })
                if self.transcriber !== source { source.stop() }
            } catch {
                guard self.transcriber === source else { return }
                self.notice = "Couldn't start dictation."
                self.stopListening()
            }
        }
    }

    func stopListening() {
        let source = transcriber
        transcriber = nil
        isListening = false
        source?.onFinish = nil
        source?.stop()
    }

    // MARK: Settings

    func updateSettings(_ new: AgentSettings) {
        if settings != new { Agent.resetLocalHistory() }
        settings = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Keys.settings) }
    }

    func recordHotKey() {
        guard recorder == nil else { return }
        HotKey.unregister() // otherwise the current shortcut fires instead of being recorded
        hotKeyError = nil
        isRecordingHotKey = true
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let cancelled = event.keyCode == escapeKeyCode
            let spec = HotKeySpec(event: event)
            MainActor.assumeIsolated { self?.finishRecording(spec, rejected: spec == nil && !cancelled) }
            return nil
        }
    }

    func cancelHotKeyRecording() {
        guard recorder != nil else { return }
        finishRecording(nil, rejected: false)
    }

    func resetHotKey() { setHotKey(HotKeySpec()) }

    private func finishRecording(_ spec: HotKeySpec?, rejected: Bool) {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        isRecordingHotKey = false
        setHotKey(spec ?? hotKey)
        if rejected { hotKeyError = "Use ⌃ or ⌘ with a key. Esc is reserved for stopping." }
    }

    private func setHotKey(_ spec: HotKeySpec) {
        if HotKey.register(spec) {
            hotKey = spec
            hotKeyError = nil
            if let data = try? JSONEncoder().encode(spec) { defaults.set(data, forKey: Keys.hotKey) }
        } else {
            hotKeyError = "\(spec.label) is unavailable. Try another shortcut."
            _ = HotKey.register(hotKey)
        }
    }
}
