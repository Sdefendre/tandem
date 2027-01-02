import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
final class SpokenCorrection: SpeechTranscriber {
    var onFinish: (@MainActor (String) -> Void)?
    var text: (@MainActor @Sendable (String) -> Void)?
    var error: (@MainActor @Sendable (String) -> Void)?
    var failure: Error?
    private(set) var stopped = false
    func start(onText: @escaping @MainActor @Sendable (String) -> Void,
               onError: @escaping @MainActor @Sendable (String) -> Void) async throws {
        if let failure { throw failure }
        text = onText
        error = onError
    }
    func stop() { stopped = true }
}

/// Drives the real panel model, run loop and chat planner against a loopback provider.
/// Defaults to offering only `wait`. The opt-in local shortcut test declines its review.
@MainActor @Suite(.serialized)
struct CorrectionFlowTests {
    private let provider: LoopbackProvider
    private let app: AppModel

    init() async throws {
        _ = NSApplication.shared
        provider = try LoopbackProvider()
        var settings = TandemCore.Settings()
        settings.baseURL = try await provider.start()
        settings.allowedTools = ["wait"]
        settings.timeoutSeconds = 30
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        app = AppModel(defaults: defaults)
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func speak(_ words: String) {
        let source = SpokenCorrection()
        app.beginListening(with: source)
        #expect(app.isListening && app.isCorrecting)
        source.onFinish?(words)
    }

    /// Starts a run whose first planner request waits for `provider.reply`.
    private func startRun(_ request: String = "What is on screen right now?") async throws {
        app.goal = request
        app.submit()
        #expect(app.isRunning)
        try await until { provider.requests.count == 1 }
    }

    private var choices: [TargetChoice] {
        ["e2", "e3"].map {
            TargetChoice(id: $0, label: "Send", role: "AXButton", app: "Mail", hint: $0)
        }
    }

    @Test(arguments: [true, false])
    func correctionInterruptsDangerousReviewWithoutApproval(typed: Bool) async throws {
        defer { app.stop(); app.hidePanel(); provider.stop() }
        var settings = app.settings
        settings.allowedTools = ["type_text", "wait"]
        app.updateSettings(settings)
        try await startRun("Type the message")
        provider.reply(LoopbackProvider.call("type_text", #"{"text":"obsolete"}"#, id: "old"))
        try await until { app.pending != nil || !app.isRunning }
        let old = try #require(app.pending?.id)
        let update = "Do not type that. Just wait."
        if typed {
            app.steeringDraft = "  " + update + "  "
            app.submitSteering()
            #expect(app.steeringDraft.isEmpty)
        } else { speak(update) }
        try #require(app.pending == nil && app.isRunning)
        app.resolveApproval(false, id: old)
        try await until { provider.requests.count == 2 || !app.isRunning }
        try #require(provider.requests.count == 2)
        #expect(provider.requests[1].contains("not executed") && provider.requests[1].contains(update))
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":1}"#, id: "new"))
        provider.reply(LoopbackProvider.call("done", #"{"message":"Left untouched."}"#, id: "end"))
        try await until { !app.isRunning }
        #expect(app.trail.last?.kind == .finished)
        #expect(app.trail.filter { $0.kind == .correction }.map(\.detail) == [update])
        #expect(!app.trail.contains { $0.title == "type_text succeeded" || $0.kind == .stopped })
    }

    @Test(arguments: [true, false])
    func correctingLocalReviewKeepsSavedDetailsPrivate(routine: Bool) async throws {
        defer { app.stop(); app.hidePanel(); provider.stop() }
        var settings = app.settings
        settings.allowedTools = ["open_app", "wait"]
        app.updateSettings(settings)
        let appEntry = Destination(url: URL(filePath: "/Applications/PrivateFixture.app"),
                                   name: "PrivateFixture", bundleID: "example.private")
        app.goal = "PrivateFixture"
        if routine {
            let task = Routine(name: "Local fixture", steps: [appEntry])
            try #require(app.launcher.save(task))
            app.submit(.routine(task))
            try await until { app.pending != nil || !app.isRunning }
            try #require(app.pending != nil)
        } else {
            app.submit(.choose([appEntry]))
            try await until { app.choice.active || !app.isRunning }
            try #require(app.choice.active)
        }
        let revision = "Wait while I read the title"
        speak(revision)
        try #require(!app.choice.active && app.pending == nil)
        try await until { !app.isRunning || !provider.requests.isEmpty }
        try #require(provider.requests.first?.contains(revision) == true)
        #expect(provider.requests.allSatisfy { !$0.contains("PrivateFixture") && !$0.contains("Local fixture") })
        provider.reply(LoopbackProvider.call("done", #"{"message":"Ready."}"#, id: "new"))
        try await until { !app.isRunning }
        #expect(app.trail.last?.kind == .finished)
        #expect(!app.trail.contains { $0.kind == .stopped })
        #expect(app.trail.filter { $0.kind == .correction }.map(\.detail) == [revision])
    }

    @Test func abandoningPartialDropsLatePlansAndManualDraftsStayLocal() async throws {
        defer { app.stop(); provider.stop() }
        let partial = SpokenCorrection()
        app.beginListening(with: partial)
        try await until { partial.text != nil }
        partial.text?("Explain the report")
        try await until { !provider.requests.isEmpty }
        app.stopListening()
        provider.reply(LoopbackProvider.call("done", #"{"message":"Old response."}"#, id: "old"))
        app.runAfterSpeaking = false
        app.goal = ""
        let manual = SpokenCorrection()
        app.beginListening(with: manual)
        try await until { manual.text != nil }
        manual.text?("Explain the new report")
        try await Task.sleep(for: .milliseconds(450))
        manual.onFinish?("Explain the new report")
        #expect(provider.requests.count == 1 && app.trail.isEmpty && !app.isRunning)
        #expect(app.goal == "Explain the new report")
    }

    @Test func localShortcutCorrectionReplansWithoutApprovingTheShortcut() async throws {
        defer { app.stop(); app.hidePanel(); provider.stop() }
        var settings = app.settings
        settings.allowedTools = ["key_combo", "wait"]
        app.updateSettings(settings)
        app.goal = "copy"
        app.submit()
        try await until { app.pending != nil || !app.isRunning }
        try #require(app.pending?.action == .keyCombo("cmd+c"))
        speak("Don't copy. Just explain.")
        try #require(app.pending == nil)
        try await until { !provider.requests.isEmpty || !app.isRunning }
        try #require(provider.requests.first?.contains("Don't copy. Just explain.") == true)
        provider.reply(LoopbackProvider.call("done", #"{"message":"Left untouched."}"#, id: "new"))
        try await until { !app.isRunning }
        #expect(app.trail.last?.kind == .finished)
        #expect(!app.trail.contains { $0.title == "key_combo succeeded" || $0.kind == .stopped })
    }

    @Test func choiceCorrectionReplansInsteadOfCancellingTheLoop() async throws {
        defer { provider.stop() }
        let desk = FixtureDesktop()
        desk.controls = Array(repeating: UIAttributes(role: "AXButton", title: "Send"), count: 2)
        let executor = MacExecutor(desktop: desk)
        var settings = app.settings
        settings.allowedTools = ["get_ui_tree", "press"]
        let chat = try ChatPlanner(goal: "Press Send", settings: settings, apiKey: "")
        let corrections = Corrections()
        var applied = [String]()
        executor.chooseTarget = { choices in
            #expect(choices.count == 2)
            corrections.add("Don't send. Explain the choices.")
            return nil
        }
        provider.reply(LoopbackProvider.call("get_ui_tree", "{}", id: "tree"))
        provider.reply(LoopbackProvider.call("press", #"{"id":"e2"}"#, id: "obsolete"))
        provider.reply(LoopbackProvider.call("done", #"{"message":"Two buttons."}"#, id: "new"))
        let ok = await AgentLoop.run(planner: chat, executor: executor, settings: settings, corrections: corrections,
            onEvent: { if case .corrected(let text) = $0 { applied.append(text) } },
            confirm: { action, _, _ in action == .getUITree })
        #expect(ok && desk.sent.isEmpty)
        #expect(applied == ["Don't send. Explain the choices."])
        #expect(provider.requests.last?.contains("not executed") == true)
    }

    @Test func typedAndSpokenRevisionsShareOneQueue() async throws {
        try await startRun()
        speak("Keep the report open")
        let mic = SpokenCorrection()
        app.beginListening(with: mic)
        try await until { mic.text != nil }
        let late = mic.onFinish
        mic.text?("Discard this partial")
        app.steeringDraft = "  Only cover the totals  "
        app.submitSteering()
        late?("Ignore this late final")
        #expect(mic.stopped && !app.isListening && !app.isCorrecting && app.correctionDraft.isEmpty)
        speak("Then wait")
        #expect(app.goal.isEmpty && app.steeringDraft.isEmpty)
        #expect(app.corrections.pending == ["Keep the report open", "Only cover the totals", "Then wait"])
        try await finishStopped()
    }

    @Test func typedChoiceStopsTheMicrophoneAndRetriesInvalidNumbers() async throws {
        try await startRun()
        let answer = Task { await app.choice.ask(choices) {} }
        defer { answer.cancel() }
        try await until { app.choice.active }
        let source = SpokenCorrection()
        app.beginListening(with: source)
        let late = source.onFinish
        app.steeringDraft = "3"
        app.submitSteering()
        late?("One")
        try #require(source.stopped && app.choice.active && app.choice.retry)
        app.steeringDraft = "2 please"
        app.submitSteering()
        try #require(!app.choice.active)
        #expect(await answer.value == "e3")
        #expect(app.corrections.pending.isEmpty && app.steeringDraft.isEmpty)
        try await finishStopped()
    }

    @Test func staleSteeringDraftIsClearedWhenNewRunStarts() async throws {
        try await startRun("First task")
        app.steeringDraft = "Unsent from earlier run"
        provider.reply(LoopbackProvider.call("done", #"{"message":"First done."}"#, id: "d1"))
        try await until { !app.isRunning }
        #expect(app.steeringDraft == "Unsent from earlier run")

        app.goal = "Second task"
        app.submit()
        #expect(app.isRunning && app.steeringDraft.isEmpty && !app.canSendSteering)
        try await until { provider.requests.count == 2 }
        app.submitSteering()
        #expect(app.corrections.pending.isEmpty)
        try await finishStopped()
    }

    @Test func firstSteeringEditStopsActiveCorrectionDictation() async throws {
        try await startRun()
        let mic = SpokenCorrection()
        app.beginListening(with: mic)
        try await until { mic.text != nil }
        let late = try #require(mic.onFinish)
        mic.text?("Spoken partial")
        #expect(app.isListening && app.isCorrecting && app.correctionDraft == "Spoken partial")

        app.steeringDraft = "U"
        #expect(mic.stopped && !app.isListening && !app.isCorrecting && app.correctionDraft.isEmpty)
        late("Late silence callback")
        #expect(app.corrections.pending.isEmpty && app.steeringDraft == "U")

        app.steeringDraft = "Use March"
        app.submitSteering()
        #expect(app.corrections.pending == ["Use March"] && app.steeringDraft.isEmpty)
        try await finishStopped()
    }

    @Test func submitSteeringReleasesPanelKeyFocus() async throws {
        try await startRun()
        let panel = FixtureKeyboardPanel()
        panel.keepsFocus = false
        app.keyboardPanelOverride = panel

        panel.isKeyWindow = true
        panel.releasedTo = nil
        app.steeringDraft = "Only cover the totals"
        app.submitSteering()
        #expect(panel.releasedTo != nil && !panel.isKeyWindow && panel.allowsKey)
        #expect(app.corrections.pending == ["Only cover the totals"])

        let answer = Task { await app.choice.ask(choices) {} }
        defer { answer.cancel() }
        try await until { app.choice.active }
        panel.isKeyWindow = true
        panel.releasedTo = nil
        app.steeringDraft = "9"
        app.submitSteering()
        #expect(app.choice.active && app.choice.retry && panel.isKeyWindow && panel.releasedTo == nil)

        app.steeringDraft = "2"
        app.submitSteering()
        #expect(!app.choice.active && !panel.isKeyWindow && panel.releasedTo != nil && panel.allowsKey)
        #expect(await answer.value == "e3")
        try await finishStopped()
    }

    @Test(arguments: [true, false])
    func keyboardDispatchRequiresReleasedFocus(keepsFocus: Bool) async throws {
        defer { provider.stop() }
        let panel = FixtureKeyboardPanel()
        panel.keepsFocus = keepsFocus
        let desk = FixtureDesktop()
        let executor = MacExecutor(desktop: desk)
        executor.keyboardPanel = app
        app.keyboardPanelOverride = panel
        desk.onDispatch = { #expect(!panel.isKeyWindow && !panel.allowsKey) }
        let actions = [Action.typeText("Draft"), .keyCombo("cmd+a")]
        for action in actions {
            panel.isKeyWindow = true
            let result = try await executor.execute(action)
            #expect(result.failed == keepsFocus)
            #expect(panel.releasedTo == desk.pid && panel.allowsKey)
        }
        #expect(desk.sent == (keepsFocus ? [] : actions))
    }

    /// Planning and early keystrokes must not build the panel window. PR #81 removed the
    /// eager panel from the planning path; resolving the lazy getter here put it back.
    @Test func keyboardLockBeforeThePanelExistsBuildsNoWindow() async throws {
        #expect(app.annotations.taskPanel == nil)
        let keyboard: any KeyboardPanel = app
        #expect(keyboard.allowsKey, "No panel means nothing is holding the keyboard")
        #expect(!keyboard.isKeyWindow)
        let wasAllowed = keyboard.allowsKey
        keyboard.allowsKey = false
        keyboard.releaseKeyboard(to: 1)
        #expect(app.annotations.taskPanel == nil, "The lock must not construct a hidden panel")
        keyboard.allowsKey = wasAllowed
        #expect(app.annotations.taskPanel == nil)

        // The lock still reaches a real panel once one exists.
        let panel = FixtureKeyboardPanel()
        panel.keepsFocus = false
        app.keyboardPanelOverride = panel
        panel.isKeyWindow = true
        keyboard.allowsKey = false
        #expect(!panel.allowsKey)
        keyboard.releaseKeyboard(to: 7)
        #expect(panel.releasedTo == 7)
        keyboard.allowsKey = wasAllowed
        #expect(panel.allowsKey)
    }

    @Test func incompleteSpeechDoesNotStartPlanning() async throws {
        defer { app.stop(); provider.stop() }
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.text != nil }
        for partial in ["Read the title and ", "Read the title and the"] {
            source.text?(partial)
            try await Task.sleep(for: .milliseconds(350))
            #expect(provider.requests.isEmpty)
        }
    }

    private func beginSpellingDictation() async throws -> (source: SpokenCorrection, switchWindow: @MainActor () -> Void) {
        let node = AXUIElementCreateApplication(60_001)
        let tree = UITree(root: node, attributes: { _ in UIAttributes(role: "AXTextField", value: "Katelyn", focused: true) },
                          children: { _ in [] })
        let snapshot = AXLiveCache.Snapshot(pid: 42, window: node, tree: tree)
        // Keep the fixture fresh even if the main actor is busy beyond the cache TTL.
        let instant = ContinuousClock.now
        var window = WindowID(node)
        let cache = AXLiveCache(cachesUnobserved: true, now: { instant },
                                focused: { (42, window) }, read: { _ in snapshot })
        let session = DictationPreload(cache: cache, now: { instant }, pointer: { .zero }, hitTest: { _, _, _ in nil })
        let source = SpokenCorrection()
        app.beginListening(with: source, session: session)
        try await until { cache.cached(42) != nil && source.text != nil }
        return (source, { window = WindowID(tag: 2) })
    }

    @Test func reusesNearbySpellingWhenSpeechAddsPunctuation() async throws {
        defer { app.stop(); provider.stop() }
        let (source, _) = try await beginSpellingDictation()
        source.text?("ask kaitlin")
        try await until { !provider.requests.isEmpty }
        #expect(provider.requests[0].contains("ask Katelyn"))
        provider.reply(LoopbackProvider.call("done", #"{"message":"Ready."}"#, id: "early"))
        source.onFinish?("  ask kaitlin.  ")
        try await until { provider.requests.count > 1 || !app.isRunning }
        #expect(provider.requests.count == 1 && app.trail.last?.kind == .finished)
        // A spoken answer without a review should not create an offscreen task window.
        #expect(app.annotations.taskPanel == nil)
    }

    @Test func speculativeBodyMatchesSubmissionEvenWithAHostedModelName() async throws {
        defer { provider.stop() }
        var settings = app.settings
        settings.model = "deepseek/deepseek-v4.1-flash-1214"
        let goal = "Explain the report title"
        let plan = try #require(try SpeculativePlan(goal: goal, settings: settings, context: []))
        defer { plan.cancel() }
        let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: "")
        let request = try planner.requestBody(liveImage: nil)
        try await until { !provider.requests.isEmpty }
        let posted = try #require(provider.requests.first)
        #expect(try ChatTransport.encode(request) == Data(posted.utf8))
        #expect(request["reasoning"] == nil && request["thinking"] == nil)
        let reply = LoopbackProvider.call("done", #"{"message":"Ready."}"#, id: "early")
        provider.reply(reply)
        let hit = try await plan.take(settings: settings, request: request)
        #expect(hit?.0 == Data(reply.utf8))
        #expect(provider.requests.count == 1)
    }

    @Test func speculativeRequestHonorsConfiguredTimeout() async throws {
        defer { provider.stop() }
        var settings = app.settings
        settings.timeoutSeconds = 1
        let goal = "Explain the report title"
        let plan = try #require(try SpeculativePlan(goal: goal, settings: settings, context: []))
        defer { plan.cancel() }
        let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: "")
        let request = try planner.requestBody(liveImage: nil)
        try await until { !provider.requests.isEmpty }
        // A default 60-second session would accept this late reply.
        let lateReply = Task {
            try await Task.sleep(for: .seconds(3))
            provider.reply("late")
        }
        defer { lateReply.cancel() }
        let reply = try await plan.take(settings: settings, request: request)
        #expect(reply == nil)
    }

    @Test(arguments: [true, false])
    func stablePartialPlansWithoutRunningAndOnlyMatchingFinalCanUseIt(refine: Bool) async throws {
        defer { app.stop(); app.hidePanel(); provider.stop() }
        var settings = app.settings
        settings.allowedTools = ["type_text", "wait"]
        app.updateSettings(settings)
        let input = SpokenCorrection()
        app.beginListening(with: input)
        try await until { input.text != nil }
        input.text?("Type obsolete")
        input.text?("Type the first draft")
        try await until { !provider.requests.isEmpty }
        try #require(provider.requests.count == 1)
        #expect(provider.requests[0].contains("Type the first draft"))
        provider.reply(LoopbackProvider.call("type_text", #"{"text":"draft"}"#, id: "speculative"))
        try await Task.sleep(for: .milliseconds(60))
        #expect(app.isListening && !app.isRunning && app.pending == nil && app.trail.isEmpty)
        if refine {
            input.text?("Explain the title")
            input.onFinish?("Explain the report title")
            try await until { provider.requests.count == 2 || app.pending != nil || !app.isRunning }
            try #require(provider.requests.count == 2 && app.pending == nil)
            #expect(provider.requests[1].contains("Explain the report title"))
            #expect(!provider.requests[1].contains("first draft"))
            provider.reply(LoopbackProvider.call("done", #"{"message":"Report."}"#, id: "final"))
            try await until { !app.isRunning }
            #expect(app.trail.last?.kind == .finished)
        } else {
            input.onFinish?("Type the first draft")
            try await until { app.pending != nil || provider.requests.count > 1 || !app.isRunning }
            #expect(provider.requests.count == 1 && app.pending?.action == .typeText("draft"))
            #expect(app.annotations.taskPanel != nil)
            app.resolveApproval(false)
            try await until { !app.isRunning }
            #expect(app.trail.last?.detail == "Approval declined.")
        }
    }

    @Test func correctionStartedBeforeChoiceStaysACorrection() async throws {
        try await startRun()
        let source = SpokenCorrection()
        app.beginListening(with: source)
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        source.onFinish?("Actually, use the other window")
        #expect(app.corrections.pending == ["Actually, use the other window"])
        #expect(!app.choice.active)
        answer.cancel()
        _ = await answer.value
        try await finishStopped()
    }

    @Test(arguments: ["two", "Cancel."])
    func lateAnswerCannotResolveReplacementChoice(_ words: String) async throws {
        try await startRun()
        let first = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        let source = SpokenCorrection()
        app.beginListening(with: source)
        first.cancel()
        _ = await first.value
        let second = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        source.onFinish?(words)
        #expect(app.choice.active)
        #expect(app.corrections.pending.isEmpty)
        second.cancel()
        _ = await second.value
        try await finishStopped()
    }

    @Test func clickDoesNotDiscardAnEarlierCorrection() async throws {
        try await startRun()
        let source = SpokenCorrection()
        app.beginListening(with: source)
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        app.resolveChoice("e3", request: app.choice.id)
        #expect(await answer.value == "e3")
        source.onFinish?("Use the second draft")
        #expect(app.corrections.pending == ["Use the second draft"])
        try await finishStopped()
    }

    @Test(arguments: ["ninety", "five please", "Number five, please."])
    func numberedChoiceRetriesAndAcceptsVoice(_ words: String) async throws {
        try await startRun()
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        speak(words)
        #expect(app.choice.retry && app.choice.active)
        speak("number two")
        if app.choice.active { answer.cancel() }
        #expect(await answer.value == "e3")
        #expect(app.corrections.pending.isEmpty)
        try await finishStopped()
    }

    @Test(arguments: ["first open Notes", "one more thing, use Notes", "number one more thing, use Notes"])
    func numericPrefixDoesNotBlockPickerCorrection(_ words: String) async throws {
        try await startRun()
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        speak(words)
        #expect(!app.choice.active)
        #expect(app.corrections.pending == [words])
        answer.cancel()
        #expect(await answer.value == nil)
        try await finishStopped()
    }

    @Test func promptRejectsEmptyAndCancelledRequests() async {
        let prompt = TargetPrompt()
        #expect(await prompt.ask([]) { Issue.record("Empty prompt"); prompt.cancel() } == nil)
        let task = Task { await prompt.ask(choices) { Issue.record("Cancelled prompt"); prompt.cancel() } }
        task.cancel()
        #expect(await task.value == nil)
        #expect(!prompt.active)
        provider.stop()
    }

    @Test func stopCancelsChoiceAndDiscardsPartialNumber() async throws {
        try await startRun()
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.text != nil }
        source.text?("two")
        source.error?("Try again")
        #expect(app.notice == "Try again")
        app.stop()
        #expect(!app.choice.active)
        answer.cancel()
        #expect(await answer.value == nil)
        try await until { !app.isRunning }
        #expect(app.goal.isEmpty)
        provider.stop()
    }

    @Test(arguments: [true, false])
    func typedPrefixSurvivesDictation(automatic: Bool) async throws {
        app.runAfterSpeaking = automatic
        app.goal = "ask kaitlin"
        let (source, _) = try await beginSpellingDictation()
        if automatic { source.onFinish?("about the release") }
        else {
            source.text?("about the release")
            app.submitDictation()
        }
        try await until { provider.requests.count == 1 }
        #expect(provider.requests[0].contains("ask kaitlin about the release"))
        #expect(!provider.requests[0].contains("Katelyn"))
        try await finishStopped()
    }

    @Test func draftSpellingExpiresOnWindowSwitch() async throws {
        defer { provider.stop() }
        app.runAfterSpeaking = false
        let (source, switchWindow) = try await beginSpellingDictation()
        source.onFinish?("ask kaitlin")
        #expect(app.currentSpelling == "ask Katelyn")
        switchWindow()
        #expect(app.currentSpelling == nil)
        #expect(app.goal == "ask kaitlin")
    }

    @Test func paddedSpokenCancelDismissesChoice() async throws {
        try await startRun()
        let answer = Task { await app.choice.ask(choices) {} }
        try await until { app.choice.active }
        speak("  Cancel. \n")
        #expect(!app.choice.active)
        answer.cancel()
        #expect(await answer.value == nil)
        try await finishStopped()
    }

    private func finishStopped() async throws {
        app.stop()
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.kind == .stopped)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_HIGHLIGHT_E2E"] == "1"),
          arguments: [false, true])
    func teachingPanelsPersistUntilClearOrRunEnd(stop: Bool) async throws {
        defer { app.stop(); app.hidePanel(); provider.stop() }
        var settings = app.settings
        settings.allowedTools = ["annotate", "clear_annotations"]
        app.updateSettings(settings)
        app.guideOnly = true
        try await startRun("Show me the control.")
        app.showPanel()
        let key = NSApp.keyWindow
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let batch = #"{"marks":[{"kind":"circle","x":100,"y":200,"width":80,"height":30}]}"#
        provider.reply(LoopbackProvider.call("annotate", batch, id: "a1"))
        try await until { provider.requests.count == 2 }
        let panels = app.annotations.panels
        try #require(!panels.isEmpty && panels.count == NSScreen.screens.count)
        try await Task.sleep(for: .milliseconds(1800)) // beyond the original callout's fade
        for (panel, screen) in zip(panels, NSScreen.screens) {
            #expect(panel.isVisible && panel.frame == screen.frame && panel.alphaValue == 1)
            #expect(panel.ignoresMouseEvents && !panel.isOpaque && panel.backgroundColor == .clear)
            #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.styleMask.contains(.titled))
            #expect(panel.level == .floating && !panel.isKeyWindow && !panel.isMainWindow)
            #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
        }
        #expect(NSApp.keyWindow === key)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        provider.reply(LoopbackProvider.call("clear_annotations", "{}", id: "a2"))
        try await until { provider.requests.count == 3 }
        #expect(app.annotations.panels.isEmpty && panels.allSatisfy { !$0.isVisible })
        provider.reply(LoopbackProvider.call("annotate", batch, id: "a3"))
        try await until { provider.requests.count == 4 }
        let final = try #require(app.annotations.panels.first)
        #expect(final.isVisible && app.pending == nil)
        if stop {
            app.stop()
            #expect(!final.isVisible)
        } else {
            provider.reply(LoopbackProvider.call("done", #"{"message":"Shown."}"#, id: "a4"))
        }
        try await until { !app.isRunning }
        #expect(!final.isVisible && app.annotations.panels.isEmpty)
        #expect(app.trail.last?.kind == (stop ? .stopped : .finished))
    }

    @Test func correctionJoinsTheRunningTaskWithoutCancellingIt() async throws {
        try await startRun()
        speak("Use the March report instead")
        #expect(app.isRunning && !app.isListening)
        #expect(app.corrections.pending == ["Use the March report instead"])
        speak("and keep the window open")
        #expect(app.corrections.pending.count == 2)

        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c1"))
        try await until { provider.requests.count == 2 }
        #expect(app.isRunning)
        #expect(app.corrections.pending.isEmpty)
        #expect(!provider.requests[0].contains("User correction"))
        let next = provider.requests[1]
        let first = try #require(next.range(of: "User correction while running: Use the March report instead"))
        let second = try #require(next.range(of: "User correction while running: and keep the window open"))
        #expect(first.lowerBound < second.lowerBound)
        #expect(!app.trail.contains { $0.kind == .correction }, "Not applied until its request succeeds")
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c2"))
        try await until { provider.requests.count == 3 }
        #expect(Array(app.trail.map(\.title).dropFirst().prefix(5))
            == ["wait", "wait succeeded", "Correction applied", "Correction applied", "wait"])
        #expect(app.trail.filter { $0.kind == .correction }.map(\.detail)
            == ["Use the March report instead", "and keep the window open"])
        #expect(!app.trail.contains { $0.kind == .stopped })
        try await finishStopped()
    }

    @Test(arguments: ["Open Calculator instead", "Cancel.", ""])
    func failedRunStopsCorrectionCaptureAndIgnoresLateSpeech(partial: String) async throws {
        try await startRun()
        defer { provider.stop() }
        speak("Check Finder first")
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.text != nil }
        let late = try #require(source.onFinish)
        source.text?(partial)

        // Fail the in-flight request without pressing Stop or ending dictation.
        provider.reply("{}")
        try await until { !app.isRunning }
        #expect(app.trail.last?.kind == .stopped)
        #expect(source.stopped && !app.isListening && !app.isCorrecting)
        #expect(app.correctionDraft.isEmpty)
        let expected = partial == "Open Calculator instead"
            ? "Check Finder first Open Calculator instead" : "Check Finder first"
        #expect(app.goal == expected)
        source.text?("Unrelated words")
        late("Open Mail")
        #expect(app.goal == expected && !app.isRunning)
        #expect(provider.requests.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LOCAL_E2E"] == "1"))
    func decliningReviewStopsCorrectionCapture() async throws {
        defer {
            app.stop()
            app.hidePanel()
            provider.stop()
        }
        var settings = app.settings
        settings.allowedTools = ["key_combo"]
        app.updateSettings(settings)
        app.goal = "copy"
        app.submit()
        try await until { app.pending != nil }
        try #require(app.pending?.action == .keyCombo("cmd+c"))
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.text != nil }
        let late = try #require(source.onFinish)
        source.text?("Open Calculator instead")
        app.resolveApproval(false)
        try await until { !app.isRunning }
        #expect(app.trail.last?.detail == "Approval declined.")
        #expect(source.stopped && !app.isListening && !app.isCorrecting)
        late("Open Mail")
        #expect(app.goal == "Open Calculator instead" && !app.isRunning)
        #expect(provider.requests.isEmpty)
    }

    @Test func stopDiscardsQueuedCorrections() async throws {
        try await startRun()
        speak("Open the other folder")
        let draft = SpokenCorrection()
        app.beginListening(with: draft)
        let late = try #require(draft.onFinish)
        app.stop()
        #expect(app.corrections.pending.isEmpty && !app.isListening)
        late("This arrives too late")
        #expect(app.corrections.pending.isEmpty)
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.detail == "Cancelled.")
        #expect(!app.trail.contains { $0.kind == .correction })
        #expect(app.goal.isEmpty && app.notice == nil)
    }

    @Test func pointerTakeoverDiscardsCorrectionsLikeStop() async throws {
        try await startRun()
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c1"))
        try await until { provider.requests.count == 2 }
        speak("Open the other folder")
        let draft = SpokenCorrection()
        app.beginListening(with: draft)
        let late = try #require(draft.onFinish)
        // The run loop reports a pointer takeover with this event, then stops.
        app.record(.tookOver)
        #expect(app.isStopping && app.corrections.pending.isEmpty && !app.isListening)
        late("This arrives too late")
        #expect(app.corrections.pending.isEmpty)
        provider.reply("{}")
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.goal.isEmpty && app.notice == AgentEvent.takeoverReason)
    }

    @Test func appliedCorrectionsJoinTheFollowUpContext() async throws {
        try await startRun("Summarize the open report window")
        speak("Use the March report instead")
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c1"))
        try await until { provider.requests.count == 2 }
        provider.reply(#"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"d1","type":"function","function":{"name":"done","arguments":"{\"message\":\"March summarized.\"}"}}]}}]}"#)
        try await until { !app.isRunning }
        #expect(app.trail.last?.kind == .finished)
        app.goal = "Now the April one"
        app.submit()
        try await until { provider.requests.count == 3 }
        #expect(provider.requests[2].contains("Correction while running: Use the March report instead"))
        try await finishStopped()
    }

    @Test func recognitionFailureKeepsThePartialAsAFollowUpDraft() async throws {
        try await startRun()
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.error != nil }
        source.text?("Use the March")
        source.error?("Speech recognition did not finish. Check the draft before running it.")
        #expect(!app.isListening && app.isRunning)
        #expect(app.corrections.pending.isEmpty, "A partial never joins the run")
        #expect(app.notice?.contains("follow-up draft") == true)
        try await finishStopped()
        #expect(app.goal == "Use the March", "Never runs by itself")
        #expect(provider.requests.count == 1)
    }

    private func failRecognition(after partial: String) async throws {
        let source = SpokenCorrection()
        app.beginListening(with: source)
        try await until { source.error != nil }
        source.text?(partial)
        source.error?("Speech recognition did not finish.")
    }

    @Test func followUpDraftKeepsSpokenOrder() async throws {
        try await startRun()
        app.steeringDraft = "Unsent"
        speak("Use the March report")
        try await failRecognition(after: "and the April")
        speak("then compare them")
        provider.reply(#"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"d1","type":"function","function":{"name":"done","arguments":"{\"message\":\"Done.\"}"}}]}}]}"#)
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.goal == "Use the March report and the April then compare them")
        #expect(app.steeringDraft == "Unsent")
        app.submitSteering()
        #expect(!app.isRunning && app.steeringDraft == "Unsent")
    }

    @Test func discardedTextCannotReorderARepeatedCorrection() async throws {
        defer { provider.stop() }
        try await startRun()
        speak("the March report")
        app.corrections.discard(at: 0, "the March report")
        try await failRecognition(after: "First open")
        speak("the March report")
        provider.reply(LoopbackProvider.call("done", #"{"message":"Done."}"#, id: "done"))
        try await until { !app.isRunning }
        #expect(app.goal == "First open the March report")
    }

    @Test func reviseKeepsASavedPartial() async throws {
        try await startRun()
        app.steeringDraft = "Half typed"
        try await failRecognition(after: "Use the March")
        app.stopAndRevise()
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.goal == "What is on screen right now? Use the March")
        #expect(app.steeringDraft == "Half typed")
        app.resetSession()
        #expect(app.steeringDraft.isEmpty)
    }

    @Test func reviseStaysAvailableWhileSpeakingACorrection() async throws {
        try await startRun()
        app.beginListening(with: SpokenCorrection())
        #expect(app.isCorrecting && app.showsRevise)
        app.stopAndRevise()
        #expect(!app.isListening)
        try await until { !app.isRunning }
        provider.stop()
        #expect(!app.showsRevise && app.goal == "What is on screen right now?")
    }

    @Test func inFlightCorrectionIsExposedUntilApplied() async throws {
        try await startRun()
        speak("Use the March report instead")
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c1"))
        try await until { provider.requests.count == 2 }
        #expect(app.corrections.sending == ["Use the March report instead"] && app.corrections.pending.isEmpty)
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c2"))
        try await until { provider.requests.count == 3 }
        #expect(app.corrections.sending.isEmpty)
        try await finishStopped()
    }

    @Test func missingSpeechAccessDuringARunNeverOpensPermissions() async throws {
        app.dictationAllowed = { false }
        try await startRun()
        app.toggleListening()
        #expect(!app.isListening && app.isRunning)
        #expect(app.notice?.contains("Microphone and Speech Recognition") == true)
        #expect(!NSApp.windows.contains { $0.title == "Tandem Permissions" && $0.isVisible })
        try await finishStopped()
    }

    @Test func correctionCaptureIsOnDeviceOnly() async throws {
        #expect(!app.makeTranscriber().requiresOnDevice)
        try await startRun()
        #expect(app.makeTranscriber().requiresOnDevice)
        let source = SpokenCorrection()
        source.failure = SpeechError.onDeviceUnavailable
        app.beginListening(with: source)
        try await until { !app.isListening }
        #expect(app.notice == SpeechError.onDeviceUnavailable.errorDescription)
        #expect(app.corrections.pending.isEmpty)
        try await finishStopped()
    }

    @Test func escapeTwiceStillStopsWhileCorrecting() async throws {
        try await startRun()
        speak("Open the other folder")
        app.beginListening(with: SpokenCorrection())
        app.escapePressed(at: 10)
        #expect(!app.isListening && app.isRunning, "The first press cancels only the spoken correction")
        app.escapePressed(at: 10.5)
        #expect(app.isStopping && app.corrections.pending.isEmpty)
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.detail == "Cancelled.")
        #expect(app.goal.isEmpty && app.notice == nil)
    }

    @Test func correctionThatMissesTheLastStepBecomesAFollowUpDraft() async throws {
        try await startRun()
        speak("Also list the open windows")
        provider.reply(#"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"d1","type":"function","function":{"name":"done","arguments":"{\"message\":\"Finder is open.\"}"}}]}}]}"#)
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.kind == .finished)
        #expect(provider.requests.count == 1)
        #expect(app.goal == "Also list the open windows")
        #expect(app.notice?.contains("submit it as a follow-up") == true)
        #expect(app.corrections.pending.isEmpty)
        #expect(!app.isRunning, "A follow-up draft never starts a run by itself")
    }

    @Test func aLongCorrectionNeverSendsPartOfAKey() async throws {
        defer { app.stop(); provider.stop() }
        try await startRun()
        app.steeringDraft = String(repeating: "x ", count: 495) + "ghp_" + String(repeating: "A", count: 36)
        app.submitSteering()
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":1}"#, id: "w1"))
        try await until { provider.requests.count == 2 || !app.isRunning }
        try #require(provider.requests.count == 2)
        #expect(provider.requests[1].contains("x x") && !provider.requests[1].contains("ghp_"))
    }

    @Test func idleDictationIsNotACorrection() throws {
        let source = SpokenCorrection()
        app.runAfterSpeaking = false
        app.beginListening(with: source)
        #expect(app.isListening && !app.isCorrecting)
        source.onFinish?("Open Notes")
        provider.stop()
        #expect(app.goal == "Open Notes" && !app.isRunning && app.corrections.pending.isEmpty)
    }

    /// Writes the Before/After panel evidence. Opt in with TANDEM_RENDER_EVIDENCE=<directory>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"] != nil))
    func renderPanelWithCorrections() async throws {
        let directory = try #require(ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"])
        app.showPanel()
        defer { app.hidePanel() }
        try await startRun("Summarize the open report window")
        speak("Use the March report instead")
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c1"))
        try await until { provider.requests.count == 2 }
        provider.reply(LoopbackProvider.call("wait", #"{"milliseconds":20}"#, id: "c2"))
        try await until { provider.requests.count == 3 }
        speak("and keep the window open")
        try await Task.sleep(for: .milliseconds(600))
        let view = try #require(app.panel.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("after-running-panel.png")
        try rep.representation(using: .png, properties: [:])?.write(to: url)
        try await finishStopped()
    }
}
