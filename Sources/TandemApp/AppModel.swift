import AppKit
import Observation
import TandemCore

/// SwiftUI also exports a `Settings` type.
typealias AgentSettings = TandemCore.Settings

struct TrailEntry: Identifiable {
    enum Kind { case goal, assistant, call, approval, success, failure, finished, stopped, info, correction }
    let id = UUID()
    let kind: Kind
    let title: String
    var detail = ""
}

struct PendingApproval: Identifiable {
    let id = UUID()
    let action: Action
    let control = ReviewTarget.title
    var routine: Routine? = nil
    var title: String { routine == nil ? action.confirmTitle(control: control) : "Run routine" }
    var arguments: String {
        guard let routine else { return action.reviewText(compact: true) }
        return routine.steps.enumerated().map { index, step in
            "\(index + 1). \(step.bundleID == nil ? "Finder" : "App") · \(Action.reveal(step.id))"
        }.joined(separator: "\n")
    }
    let reason: String
    /// Shown on its own line, outside the truncated reason.
    let disclosure: String?
    /// Approve stays inert until then, so clicks queued before the card appeared can't land on it.
    let unlocksAt = ProcessInfo.processInfo.systemUptime + 0.8
}

@MainActor @Observable
final class AppModel {
    private(set) var settings: AgentSettings
    private(set) var hotKey: HotKeySpec?
    private let shortcut: HotKey
    var guideOnly = false {
        didSet { if oldValue != guideOnly { cancelPlanning(); draftPointer = nil; Agent.resetLocalHistory() } }
    }
    var runAfterSpeaking: Bool {
        didSet {
            if !runAfterSpeaking { cancelPlanning() }
            defaults.set(runAfterSpeaking, forKey: Keys.runAfterSpeaking)
        }
    }
    private let defaults: UserDefaults
    private let replies: SpokenReplies

    var runSettings: AgentSettings {
        var profile = settings
        if guideOnly || profile.liveVision {
            let readOnly = AgentSettings.readOnlyTools
            profile.allowedTools = profile.allowedTools?.intersection(readOnly) ?? readOnly
            profile.instructions += "\nGuide mode. Explain and point to controls in the current app. Never perform a change."
        }
        return profile
    }

    var goal = "" {
        didSet {
            localSpelling = nil
            if oldValue != goal && (!isListening || SpeculativePlan.normalized(oldValue) != SpeculativePlan.normalized(goal)) {
                cancelPlanning()
            }
            // Re-typing a removed reference must not resurrect an abandoned target.
            if draftPointer?.matches(goal) == false { draftPointer = nil }
        }
    }
    private var localSpelling: (@MainActor () -> String?)?
    var currentSpelling: String? { localSpelling?() }
    var notice: String?
    var hotKeyError: String?
    private(set) var trail: [TrailEntry] = []
    private(set) var isRunning = false
    private(set) var acting = false
    private(set) var isStopping = false
    private(set) var pending: PendingApproval?
    private(set) var isListening = false
    private(set) var arrowApp: String?
    private(set) var arrowFeedback = ""
    @ObservationIgnored private var arrowSequence: Task<Void, Never>?
    @ObservationIgnored private var arrowMonitor: Task<Void, Never>?
    /// Dictation started during a run. Its final transcript joins the running task instead of starting one.
    private(set) var isCorrecting = false
    private(set) var correctionDraft = ""
    /// Unsent text belongs to the user, independently of both dictation and the follow-up goal.
    var steeringDraft = "" {
        didSet {
            if isCorrecting, steeringDraft != oldValue, !steeringDraft.isEmpty {
                stopListening()
            }
        }
    }
    var canSendSteering: Bool {
        isRunning && !isStopping && steeringDraft.contains { $0.isLetter || $0.isNumber }
    }
    /// Typed and spoken corrections the running task has not reached yet. Stop discards them.
    let corrections = Corrections()
    let choice = TargetPrompt()
    let launcher: Launcher
    /// A prompt arriving mid-utterance must not take ownership of an ongoing correction.
    private(set) var listeningChoiceID: UUID?
    /// Revise stays on screen for the whole run, including while a correction is spoken.
    var showsRevise: Bool { isRunning }
    private(set) var isRecordingHotKey = false
    private(set) var targetName: String?
    private(set) var focusRequest = 0

    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var target: NSRunningApplication?
    @ObservationIgnored private var transcriber: (any SpeechTranscriber)?
    @ObservationIgnored private var planningDelay: Task<Void, Never>?
    @ObservationIgnored private var speculativePlan: SpeculativePlan?
    @ObservationIgnored private var preload: DictationPreload?
    @ObservationIgnored private var draftPointer: PointerContext?
    @ObservationIgnored private var lastEscape: TimeInterval = 0
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var recorder: Any?
    @ObservationIgnored private var panelStorage: FloatingPanel?
    /// Kept on the model so a foreground keystroke can be locked out before any panel exists.
    @ObservationIgnored private var keyboardAllowed = true
    @ObservationIgnored var keyboardPanelOverride: (any KeyboardPanel)?
    private var activeKeyboardPanel: (any KeyboardPanel)? { keyboardPanelOverride ?? panelStorage }
    @ObservationIgnored let annotations = AnnotationOverlay()
    @ObservationIgnored private var conversations: [ConversationScope: [ConversationTurn]] = [:]
    @ObservationIgnored private var activeRequest = ""
    /// Corrections the running task applied. Follow-ups see them; Revise restores only `activeRequest`.
    @ObservationIgnored private var appliedCorrections: [String] = []
    @ObservationIgnored var dictationAllowed = {
        Permission.microphone.status == .granted && Permission.speech.status == .granted
    }
    @ObservationIgnored private var activeScope: ConversationScope?
    @ObservationIgnored private var reviseAfterStopping = false
    private let windows = WindowHost()
    private let permissionRequests = PermissionRequests()

    private enum Keys {
        static let runAfterSpeaking = "runAfterSpeaking"
        static let settings = "settings"
        static let hotKey = "hotKey"
    }

    init(defaults: UserDefaults = .standard, replies: SpokenReplies = SpokenReplies(), shortcut: HotKey = .shared) {
        launcher = Launcher(defaults: defaults)
        self.shortcut = shortcut
        self.replies = replies
        self.defaults = defaults
        runAfterSpeaking = defaults.object(forKey: Keys.runAfterSpeaking) as? Bool ?? true
        settings = defaults.data(forKey: Keys.settings)
            .flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) } ?? AgentSettings()
    }

    var panel: FloatingPanel {
        if let panelStorage { return panelStorage }
        let created = FloatingPanel(rootView: PanelView(model: self))
        // A lock taken while the panel did not exist yet still applies to the new one.
        created.allowsKey = keyboardAllowed
        annotations.taskPanel = created
        panelStorage = created
        return created
    }

    func launch(showPanelImmediately: Bool) {
        NSApp.setActivationPolicy(.accessory)
        launcher.refresh()
        launcher.clips.start()
        startHotKey()
        installEscapeMonitors()
        installTakeoverMonitor()
        AXLiveCache.shared.startObserving()
        if showPanelImmediately || Permission.accessibility.status == .granted {
            showPanel()
        } else {
            showPermissions()
        }
    }

    // MARK: Panel

    /// During a run the shortcut starts or cancels a spoken correction. Otherwise it shows or hides the panel.
    func hotKeyPressed() {
        // Pressing the existing binding while recording keeps it without toggling the panel.
        if isRecordingHotKey { return cancelHotKeyRecording() }
        guard isRunning else { return togglePanel() }
        showPanel()
        toggleListening()
    }

    func togglePanel() {
        if panelStorage?.isVisible == true { hidePanel() } else { showPanel() }
    }

    func showPanel() {
        if !panel.isVisible { positionPanel() }
        if isRunning || arrowApp != nil {
            panel.orderFrontRegardless() // never take keyboard focus from the target mid-task
        } else {
            captureTarget()
            panel.allowsKey = true
            panel.makeKeyAndOrderFront(nil)
            focusRequest += 1
        }
    }

    func hidePanel() {
        replies.interrupt()
        stopListening()
        launcher.close()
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

    func showLauncherSettings() {
        windows.show("launcher", title: "Tandem Launcher") { LauncherSettings(launcher: self.launcher, form: LauncherForm()) }
    }

    func toggleLauncher() {
        guard !isRunning, !isListening, arrowApp == nil, !guideOnly, !settings.liveVision else { return }
        if launcher.visible { launcher.close() } else { launcher.show() }
        showPanel()
    }

    func showSettings() {
        windows.show("settings", title: "Tandem Settings") { SettingsView(model: self, form: SettingsForm(model: self)) }
    }

    func showPermissions() {
        guard !isRunning, !isListening, arrowApp == nil else { return }
        windows.show("permissions", title: "Tandem Permissions") {
            PermissionsView(requests: permissionRequests) { [weak self] in
                self?.openPanelFromPermissions()
            }
        }
    }

    func openPanelFromPermissions() {
        guard !isRunning, !isListening, arrowApp == nil else { return }
        windows.close("permissions")
        showPanel()
    }

    // MARK: Running

    @MainActor
    private final class LauncherRunState {
        var superseded = false
    }

    /// Only model-backed requests need a provider. A failed lookup keeps the draft editable.
    private func providerKey(for settings: AgentSettings, draft: String) -> String? {
        func fail(_ message: String, openSettings: Bool = true) -> String? {
            notice = message
            goal = draft
            if openSettings { showSettings() }
            return nil
        }
        guard let endpoint = ProviderEndpoint(settings.baseURL) else {
            return fail("Check the provider URL in Settings.")
        }
        do {
            let key = try KeychainStore.read(account: endpoint.account) ?? ""
            guard !key.isEmpty || endpoint.isLoopback else {
                return fail("No API key is saved for \(settings.baseURL). Add one in Settings.")
            }
            return key
        } catch {
            return fail("Couldn't read the API key from the Keychain.", openSettings: false)
        }
    }

    func submitSteering() {
        guard canSendSteering else { return }
        let text = steeringDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCorrecting { stopListening() }
        steeringDraft = ""
        if choice.active {
            answerChoice(text, request: choice.id)
        } else {
            acceptCorrection(text, pointer: nil, local: nil)
        }
        if !choice.active { releaseSteeringKeyboard() }
    }

    private func releaseSteeringKeyboard() {
        guard let panel = activeKeyboardPanel else { return }
        let wasAllowed = panel.allowsKey
        panel.allowsKey = false
        defer { panel.allowsKey = wasAllowed }
        if panel.isKeyWindow {
            panel.releaseKeyboard(to: steeringReleasePID())
        } else if let floating = panel as? FloatingPanel, floating.isVisible {
            floating.makeFirstResponder(nil)
        }
    }

    private func steeringReleasePID() -> pid_t {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid(), front.bundleIdentifier != "com.apple.loginwindow" {
            return front.processIdentifier
        }
        return target?.processIdentifier ?? 0
    }

    func submit(_ selected: QuickAction? = nil) {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning, !isStopping, arrowApp == nil else { return }
        let plan = speculativePlan
        speculativePlan = nil
        launcher.close()
        replies.interrupt()
        annotations.clear()
        notice = nil
        let spelled = currentSpelling
        var pointer = finishListening(.submitted)
        if let draftPointer, draftPointer.matches(text), draftPointer.isCurrent() {
            pointer = draftPointer
        }
        draftPointer = nil
        let settings = runSettings
        let draft = goal
        captureTarget()
        activeRequest = text
        appliedCorrections = []
        activeScope = ConversationScope(settings: settings)
        goal = ""
        steeringDraft = ""
        trail = [TrailEntry(kind: .goal, title: text, detail: targetName.map { "In \($0)" } ?? "")]
        lastEscape = 0
        isRunning = true
        isStopping = false
        runTask = Task {
            defer { plan?.cancel() }
            let local: QuickAction?
            if let selected { local = selected }
            else { local = await launcher.match(text, settings: settings) }
            if let local {
                // Neither clipboard text nor routine paths belong in a later provider request.
                activeScope = nil
                let timeout = Task {
                    try await Task.sleep(for: .seconds(max(1, min(1800, settings.timeoutSeconds))))
                    self.notice = "Local command timed out."
                    self.stop()
                }
                defer { timeout.cancel() }
                if case .paste = local, settings.permits("type_text"), !Task.isCancelled {
                    await handFocusToTarget()
                }
                let state = LauncherRunState()
                let success = await launcher.run(local, settings: settings, target: target?.processIdentifier,
                    superseded: {
                        state.superseded = !self.corrections.pending.isEmpty
                        return state.superseded
                    },
                    choose: { items in
                        let choice = await self.chooseTarget(items)
                        state.superseded = !self.corrections.pending.isEmpty
                        return state.superseded ? nil : choice
                    },
                    review: { action, reason, routine in
                        let approved = await self.requestApproval(action, reason, nil, routine: routine)
                        state.superseded = !self.corrections.pending.isEmpty
                        return approved && !state.superseded
                    }, event: { if !state.superseded { self.record($0) } })
                if !state.superseded || Task.isCancelled {
                    runEnded(succeeded: success)
                    if launcher.visible { trail.removeAll(); showPanel() }
                    return
                }
            }
            // Only the correction may leave the app after a launcher review.
            // Do not include the original draft, picked item or saved routine.
            let request = local == nil ? text : "The local command was cancelled. Follow the updated request only."
            // An app launch establishes its own focus. Avoid activating the previous
            // app and waiting for it before opening the app the user asked for.
            if !Agent.handlesLocally(request, settings: settings) {
                await handFocusToTarget()
            }
            let succeeded: Bool
            if Task.isCancelled {
                record(.stopped("Stopped before starting."))
                succeeded = false
            } else {
                succeeded = await Agent.run(
                    goal: request, settings: settings, providerKey: { self.providerKey(for: settings, draft: draft) },
                    context: activeScope.flatMap { conversations[$0] } ?? [],
                    corrections: corrections, pointer: local == nil ? pointer : nil, speculativePlan: local == nil ? plan : nil,
                    highlight: { point, title in Callout.shared.show(at: point, summary: title) },
                    overlay: annotations, keyboardPanel: self,
                    localGoal: local == nil ? spelled : nil, choose: chooseTarget,
                    onEvent: { event in self.record(event) },
                    confirm: { action, reason, disclosure in await self.requestApproval(action, reason, disclosure) })
            }
            runEnded(succeeded: succeeded)
        }
    }

    func stop() {
        replies.interrupt()
        guard isRunning else { return stopListening() }
        guard !isStopping else { return }
        Callout.shared.hide()
        annotations.clear()
        isStopping = true
        discardCorrections()
        append(.info, "Stop requested")
        runTask?.cancel()
        choice.cancel()
        resolveApproval(false)
    }

    /// Ends any spoken correction and drops queued ones, so a late transcript is ignored.
    private func discardCorrections() {
        stopListening()
        corrections.cancelRun()
    }

    /// Cancels the current run, then returns its original request as an editable draft.
    /// It deliberately never starts another run. The user must review and submit the
    /// revised text, preserving the usual approval and execution safeguards.
    func stopAndRevise() {
        guard isRunning, !isStopping else { return }
        reviseAfterStopping = true
        stop()
    }

    private func chooseTarget(_ items: [TargetChoice]) async -> String? {
        guard corrections.pending.isEmpty else { return nil }
        return await choice.ask(items) { showPanel() }
    }

    func resolveChoice(_ target: String?, request: UUID) {
        if listeningChoiceID == request { stopListening() }
        choice.resolve(target, request: request)
    }

    private func answerChoice(_ words: String, request: UUID) {
        guard choice.active, choice.id == request else { return }
        if let number = TargetChoice.number(words, count: choice.items.count) {
            choice.resolve(choice.items[number - 1].id, request: request)
        } else if words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) == "cancel" {
            choice.resolve(nil, request: request)
        } else if let correction = Self.dictatedWords(words), !TargetChoice.isNumberAttempt(correction) {
            acceptCorrection(correction, pointer: nil, local: nil)
        } else { choice.retry = true }
    }

    /// The arrow explicitly accepts the current partial without waiting for a pause.
    func submitDictation() {
        guard isListening else { return }
        if isCorrecting {
            if let request = listeningChoiceID {
                let words = correctionDraft
                stopListening()
                return answerChoice(words, request: request)
            }
            let text = correctionDraft
            let local = preload?.spelled(text)
            let pointer = finishListening(isRunning ? .submitted : .cancelled)
            return acceptCorrection(text, pointer: pointer, local: local)
        }
        submit()
    }

    /// Gives keyboard focus back to the app the user was in before the agent starts typing.
    private func handFocusToTarget() async {
        panelStorage?.allowsKey = false
        defer { panelStorage?.allowsKey = true }
        if let panel = panelStorage, panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        } else if !NSApp.isActive, let target, !target.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier {
            // The target is already frontmost and the panel has no keyboard focus to release.
            return
        }
        if let app = target, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            _ = app.activate(options: [])
        } else if NSApp.isActive {
            NSApp.deactivate()
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    private func runEnded(succeeded: Bool) {
        choice.cancel()
        resolveApproval(false)
        if listeningChoiceID != nil { stopListening() }
        // An unfinished correction can become a follow-up draft, never a pointer to this run.
        if isCorrecting { preload?.finish(.cancelled) }
        // Failures and declined reviews can end a run without going through stop().
        // Release the mic and keep only the words already heard, in spoken order.
        if !succeeded && isCorrecting {
            let partial = Self.dictatedWords(correctionDraft)
            stopListening()
            if let partial { corrections.savePartial(partial) }
        }
        runTask = nil
        acting = false
        isRunning = false
        isStopping = false
        keyboardAllowed = true
        panelStorage?.allowsKey = true
        let unapplied = corrections.drain()
        if reviseAfterStopping {
            reviseAfterStopping = false
            // Keep any partial that recognition saved during the run after the request.
            goal = ([activeRequest] + unapplied).joined(separator: " ")
            notice = "Stopped. Some actions may already have run. Edit the request, verify the target, then submit when ready."
            // Stopping to edit is an explicit request to reclaim the panel, so restore
            // keyboard focus only after the cancelled task has completely ended.
            showPanel()
        } else {
            offerAsFollowUp(unapplied)
            if panelStorage?.isVisible == true, !isListening { focusRequest += 1 }
        }
    }

    /// A correction joins the running task at its next step. Once the task has ended,
    /// it becomes an editable follow-up draft and never starts a run by itself.
    private func acceptCorrection(_ text: String, pointer: PointerContext?, local: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        guard isRunning else { return offerAsFollowUp([Corrections.clip(trimmed)]) }
        guard !isStopping else { return }
        corrections.add(trimmed, pointer: pointer, local: local)
        // Queue first. The suspended loop must distinguish this dismissal from
        // a user rejection, without ever granting the obsolete action approval.
        if listeningChoiceID != nil { stopListening() }
        choice.cancel()
        resolveApproval(false)
    }

    private func offerAsFollowUp(_ texts: [String]) {
        guard keepAsDraft(texts.joined(separator: " ")) else { return }
        notice = "The task ended before your correction was applied. Review it, then submit it as a follow-up."
    }

    private func keepAsDraft(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        goal = goal.isEmpty ? text : goal + " " + text
        return true
    }

    /// Starts a clean conversation. A running task remains the only authority that
    /// can change the desktop, so reset is intentionally unavailable until it ends.
    func resetSession() {
        guard !isRunning else { return }
        replies.interrupt()
        annotations.clear()
        stopListening()
        conversations.removeAll()
        Agent.resetLocalHistory()
        goal = ""
        steeringDraft = ""
        notice = nil
        trail.removeAll()
        target = nil
        targetName = nil
        activeRequest = ""
        activeScope = nil
        reviseAfterStopping = false
    }

    // Never play into an open mic, including a correction that outlives its run.
    // Only terminal events carry the final answer. Stream fragments can be revised.
    private func speak(_ text: String) {
        guard settings.speakReplies, !isListening, !isStopping else { return }
        replies.speak(text)
    }

    func record(_ event: AgentEvent) {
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
        case .result(let name, let status, let change):
            acting = false
            switch status {
            case .ok: append(.success, "\(name) succeeded", change?.summary ?? "")
            case .failed: append(.failure, "\(name) failed")
            case .denied: append(.info, "\(name) denied", "Not executed.")
            case .cancelled: append(.info, "\(name) cancelled", "Not executed.")
            case .skipped: append(.info, "\(name) skipped", "Not executed.")
            case .interrupted: append(.info, "\(name) interrupted", "Check the target before retrying. The action may have taken effect.")
            }
        case .finished(let summary):
            // The finished report can append evidence to the streamed answer.
            if let last = trail.last, last.kind == .assistant,
               summary == last.detail || summary.hasPrefix(last.detail + "\n") {
                trail.removeLast()
            }
            append(.finished, "Finished", summary)
            speak(summary)
            if let activeScope, !activeRequest.isEmpty {
                let request = ([activeRequest] + appliedCorrections.map { "Correction while running: " + $0 })
                    .joined(separator: "\n")
                conversations[activeScope, default: []].append(ConversationTurn(request: request, report: summary))
                conversations[activeScope] = ConversationContext.bounded(conversations[activeScope] ?? [])
            }
        case .tookOver:
            replies.interrupt()
            // Moving the pointer during agent motion is a takeover, the same as stopping.
            Callout.shared.hide()
            annotations.clear()
            isStopping = true
            notice = AgentEvent.takeoverReason
            discardCorrections()
        case .stopped(let reason):
            append(.stopped, "Stopped", reason)
            speak(reason)
        case .corrected(let text):
            appliedCorrections.append(text)
            append(.correction, "Correction applied", text)
        }
    }

    private func append(_ kind: TrailEntry.Kind, _ title: String, _ detail: String = "") {
        trail.append(TrailEntry(kind: kind, title: title, detail: detail))
        if trail.count > 400 { trail.removeFirst(trail.count - 400) }
    }

    // MARK: Approval

    /// Suspends the agent until the user decides. Cancellation, Stop or a newer request resolve it as declined.
    private func requestApproval(_ action: Action, _ reason: String, _ disclosure: String?,
                                 routine: Routine? = nil) async -> Bool {
        guard corrections.pending.isEmpty else { return false }
        let request = PendingApproval(action: action, routine: routine, reason: reason, disclosure: disclosure)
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
            guard !isAgentSynthetic(event) else { return }
            if event.type == .keyDown && event.keyCode == escapeKeyCode { return }
            MainActor.assumeIsolated {
                if self?.arrowApp != nil { self?.stopListening(); return }
                guard let self, self.isRunning, !self.isStopping, self.pending == nil, !self.choice.active else { return }
                self.notice = AgentEvent.takeoverReason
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
        if arrowApp != nil {
            stopListening()
            return true
        }
        guard let panel = panelStorage, panel.isVisible, window == panel.windowNumber, pending == nil else { return false }
        if launcher.visible { launcher.close(); focusRequest += 1 }
        else { hidePanel() }
        return true
    }

    func escapePressed(at time: TimeInterval) {
        // A spoken correction is cancelled by the first press, which still counts toward stopping the run.
        if isListening || arrowApp != nil || draftPointer != nil { stopListening() }
        // The final reply can still be playing after the run has ended.
        guard isRunning || settings.speakReplies else { return }
        if time - lastEscape <= 1 {
            lastEscape = 0
            if isRunning { stop() } else { replies.interrupt() }
        } else {
            lastEscape = time
        }
    }

    // MARK: Voice Arrows

    func startVoiceArrows() {
        guard !isRunning, !isListening, !isStopping, arrowApp == nil, runSettings.permits("key_combo") else { return }
        guard Permission.microphone.status == .granted, Permission.speech.status == .granted,
              Permission.accessibility.status == .granted else {
            notice = "Voice Arrows needs Accessibility, Microphone and Speech Recognition."
            showPermissions()
            return
        }
        guard let destination = ArrowTarget() else {
            notice = "Focus a window in another app first."
            showPanel()
            return
        }
        if !panel.isVisible { positionPanel() }
        panel.allowsKey = false
        if panel.isKeyWindow { panel.orderOut(nil) }
        panel.orderFrontRegardless()
        beginArrows(name: destination.name, current: { destination.current }, send: destination.send) {
            let source = AppleSpeechTranscriber(endOnSilence: true)
            source.arrowMode = true
            return source
        }
    }

    func beginArrows(name: String, current: @escaping @MainActor () -> Bool,
                     send: @escaping @MainActor (VoiceArrow) -> Bool,
                     makeSource: @escaping @MainActor () -> any SpeechTranscriber) {
        guard !isRunning, !isListening, !isStopping, arrowApp == nil, runSettings.permits("key_combo") else { return }
        replies.interrupt()
        annotations.clear()
        draftPointer = nil
        launcher.close()
        arrowApp = name
        arrowFeedback = "Say left, right, up or down"
        notice = nil
        append(.info, "Voice Arrows · " + name)
        arrowMonitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, self.arrowApp != nil else { return }
                if !current() {
                    self.notice = "Voice Arrows stopped because focus changed."
                    self.stopListening()
                    return
                }
            }
        }
        listenForArrows(send: send, makeSource: makeSource)
    }

    private func listenForArrows(send: @escaping @MainActor (VoiceArrow) -> Bool,
                                 makeSource: @escaping @MainActor () -> any SpeechTranscriber) {
        let source = makeSource()
        source.onFinish = { [weak self, weak source] final in
            guard let self, let source, self.transcriber === source else { return }
            self.transcriber = nil
            source.onFinish = nil
            source.stop()
            let command = final.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            guard !["", "cancel", "stop", "never mind", "nevermind"].contains(command) else {
                self.stopListening()
                return
            }
            guard let arrows = VoiceArrow.parse(command) else {
                self.arrowFeedback = "Ignored · Say only directions"
                self.listenForArrows(send: send, makeSource: makeSource)
                return
            }
            self.arrowSequence = Task { [weak self] in
                var sent = ""
                for arrow in arrows {
                    if !sent.isEmpty {
                        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    }
                    guard !Task.isCancelled, let self, let app = self.arrowApp else { return }
                    guard self.runSettings.permits("key_combo"), send(arrow) else {
                        self.notice = "Voice Arrows stopped. Check the target window and permissions."
                        self.stopListening()
                        return
                    }
                    sent += arrow.symbol + " "
                    self.arrowFeedback = sent
                    self.append(.success, "Sent " + arrow.symbol, app)
                }
                guard !Task.isCancelled, let self, self.arrowApp != nil else { return }
                self.arrowSequence = nil
                self.listenForArrows(send: send, makeSource: makeSource)
            }
        }
        transcriber = source
        isListening = true
        Task { [weak self, weak source] in
            guard let self, let source, self.transcriber === source else { return }
            do {
                try await source.start(
                    onText: { [weak self, weak source] text in
                        guard let self, let source, self.transcriber === source else { return }
                        self.arrowFeedback = text
                    },
                    onError: { [weak self, weak source] message in
                        guard let self, let source, self.transcriber === source else { return }
                        self.stopListening()
                        self.notice = message
                    })
                if self.transcriber !== source { source.stop() }
            } catch {
                guard self.transcriber === source else { return }
                self.notice = (error as? SpeechError)?.errorDescription ?? "Couldn't start dictation."
                self.stopListening()
            }
        }
    }

    // MARK: Dictation

    func toggleListening() {
        guard !isStopping else { return }
        if isListening || arrowApp != nil { return stopListening() }
        guard dictationAllowed() else {
            notice = "Dictation needs Microphone and Speech Recognition access."
            // An activating window would take focus from the app the task is using.
            if isRunning { notice! += " Open Tandem Permissions after the task." } else { showPermissions() }
            return
        }
        beginListening(with: makeTranscriber())
    }

    /// A correction always ends on a pause and stays on this Mac. The run is already
    /// authorized, and its approvals still apply.
    func makeTranscriber() -> AppleSpeechTranscriber {
        AppleSpeechTranscriber(endOnSilence: runAfterSpeaking || isRunning, requiresOnDevice: isRunning)
    }

    private static func dictatedWords(_ transcript: String) -> String? {
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let command = words.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return ["cancel", "stop", "never mind", "nevermind"].contains(command) ? nil : words
    }

    private func cancelPlanning() {
        planningDelay?.cancel()
        planningDelay = nil
        speculativePlan?.cancel()
        speculativePlan = nil
    }

    // Only prefetch a first model response. Focus handoff, target resolution,
    // approval and every tool (including local shortcuts) still require submit.
    private func planPartial(_ partial: String) {
        guard planningDelay == nil, runAfterSpeaking, let words = Self.dictatedWords(partial),
              !SpeechEndpoint.needsContinuation(words) else { return }
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = runSettings
        guard !settings.liveVision, let endpoint = ProviderEndpoint(settings.baseURL), endpoint.isLoopback else { return }
        planningDelay = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                guard let self, self.isListening, !self.isRunning,
                      await self.launcher.match(text, settings: settings) == nil,
                      !Task.isCancelled, self.runSettings == settings else { return }
                let context = ConversationScope(settings: settings).flatMap { self.conversations[$0] } ?? []
                self.speculativePlan = try SpeculativePlan(goal: self.currentSpelling ?? text, settings: settings, context: context)
            } catch {
                // Cancellation or a cold provider leaves the normal submission path intact.
            }
        }
    }

    func beginListening(with source: any SpeechTranscriber, session: DictationPreload = DictationPreload()) {
        guard !isListening, !isStopping else { return }
        replies.interrupt()
        launcher.close()
        let correcting = isRunning
        // Keep the editable draft verbatim so a cancelled or empty final result
        // can undo transient partial text without changing its whitespace.
        let originalDraft = goal
        let prefix = correcting ? "" : goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let automatic = runAfterSpeaking
        draftPointer = nil
        preload = session
        if let apple = source as? AppleSpeechTranscriber {
            apple.onDeviceStart = { [weak session] in session?.start() }
        } else {
            session.start()
        }
        transcriber = source
        isListening = true
        isCorrecting = correcting
        listeningChoiceID = correcting && choice.active ? choice.id : nil
        if !correcting { notice = nil }
        source.onFinish = { [weak self, weak source] final in
            guard let self, let source, self.transcriber === source, self.preload === session else { return }
            if self.listeningChoiceID != nil {
                self.correctionDraft = final
                return self.submitDictation()
            }
            guard let spoken = Self.dictatedWords(final) else {
                self.stopListening()
                if !correcting { self.goal = originalDraft }
                return
            }
            session.heard(spoken)
            if correcting {
                self.correctionDraft = spoken
                return self.submitDictation()
            }
            self.goal = prefix.isEmpty ? spoken : prefix + " " + spoken
            self.localSpelling = session.draftSpelling(spoken, prefix: prefix)
            if automatic { self.submit() }
            else { self.draftPointer = self.finishListening(.draft) }
        }
        Task { [weak self, weak source] in
            guard let self, let source, self.transcriber === source, self.preload === session else { return }
            do {
                try await source.start(
                    onText: { [weak self, weak source, session] text in
                        guard let self, let source, self.transcriber === source, self.preload === session else { return }
                        session.heard(text)
                        if correcting { self.correctionDraft = text; return }
                        self.goal = prefix.isEmpty ? text : prefix + " " + text
                        if automatic { self.planPartial(text) }
                        // The submit arrow can accept this partial. Only spell its spoken suffix.
                        self.localSpelling = { [weak session] in session?.draftSpelling(text, prefix: prefix)?() }
                    },
                    onError: { [weak self, weak source] message in
                        guard let self, let source, self.transcriber === source, self.preload === session else { return }
                        let partial = self.listeningChoiceID == nil ? self.correctionDraft.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                        self.stopListening()
                        self.notice = message
                        // Keep what was heard as a draft. It never joins the run or starts one.
                        guard correcting, partial.contains(where: { $0.isLetter || $0.isNumber }) else { return }
                        if self.isRunning { self.corrections.savePartial(partial) } else { _ = self.keepAsDraft(partial) }
                        self.notice = message + " What was heard is saved as a follow-up draft."
                    })
                if self.transcriber !== source { source.stop() }
            } catch {
                guard self.transcriber === source, self.preload === session else { return }
                self.notice = (error as? SpeechError)?.errorDescription ?? "Couldn't start dictation."
                self.stopListening()
            }
        }
    }

    func stopListening() {
        if arrowApp != nil {
            arrowSequence?.cancel()
            arrowSequence = nil
            arrowMonitor?.cancel()
            arrowMonitor = nil
            arrowApp = nil
            arrowFeedback = ""
            keyboardAllowed = true
            panelStorage?.allowsKey = true
            append(.stopped, "Voice Arrows stopped")
        }
        draftPointer = nil
        _ = finishListening(.cancelled)
    }

    private func finishListening(_ outcome: DictationPreload.Outcome) -> PointerContext? {
        cancelPlanning()
        let source = transcriber
        transcriber = nil
        let pointer = preload?.finish(outcome)
        preload = nil
        isListening = false
        isCorrecting = false
        listeningChoiceID = nil
        correctionDraft = ""
        source?.onFinish = nil
        source?.stop()
        return pointer
    }

    // MARK: Settings

    func updateSettings(_ new: AgentSettings) {
        if !new.speakReplies { replies.interrupt() }
        if settings != new { cancelPlanning(); draftPointer = nil; Agent.resetLocalHistory() }
        if new.liveVision { launcher.close() }
        settings = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Keys.settings) }
    }

    func startHotKey() {
        shortcut.onPress = { [weak self] in self?.hotKeyPressed() }
        let saved = defaults.data(forKey: Keys.hotKey)
            .flatMap { try? JSONDecoder().decode(HotKeySpec.self, from: $0) } ?? HotKeySpec()
        setHotKey(saved, save: false)
    }

    func recordHotKey() {
        guard recorder == nil else { return }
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
        if let spec { setHotKey(spec) }
        if rejected { hotKeyError = "Use ⌃ or ⌘ with a key. Esc is reserved for stopping." }
    }

    private func setHotKey(_ spec: HotKeySpec, save: Bool = true) {
        if hotKey?.keyCode == spec.keyCode && hotKey?.modifiers == spec.modifiers {
            hotKeyError = nil
            return
        }
        let status = hotKey.map { "\($0.label) is still active." } ?? "No shortcut is active."
        switch shortcut.register(spec) {
        case .handler:
            hotKeyError = "Tandem couldn't install the shortcut handler. \(status) Try again or restart Tandem."
        case .unavailable:
            hotKeyError = "\(spec.label) is unavailable. \(status) Try another shortcut."
        case nil:
            hotKey = spec
            hotKeyError = nil
            if save, let data = try? JSONEncoder().encode(spec) { defaults.set(data, forKey: Keys.hotKey) }
        }
    }
}

// A review can open the first panel after a run starts. Resolve it when the
// executor needs the keyboard so a reply alone never constructs a window.
extension AppModel: KeyboardPanel {
    /// The keyboard lock must work before any panel exists. Asking the lazy `panel`
    /// getter here would build a hidden window during planning, which #81 set out to avoid.
    var allowsKey: Bool {
        get { activeKeyboardPanel?.allowsKey ?? true }
        set {
            keyboardAllowed = newValue
            activeKeyboardPanel?.allowsKey = newValue
        }
    }

    var isKeyWindow: Bool { activeKeyboardPanel?.isKeyWindow ?? false }
    func releaseKeyboard(to pid: pid_t) { activeKeyboardPanel?.releaseKeyboard(to: pid) }
}
