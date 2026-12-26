import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
private final class TestSpeaker: SpeechSynthesizing {
    var active: String?
    var queued: [String] = []
    var history: [String] = []
    var onEnqueue: (() -> Void)?

    func enqueue(_ sentence: String) {
        history.append(sentence)
        if active == nil { active = sentence } else { queued.append(sentence) }
        onEnqueue?()
    }

    func interrupt() {
        active = nil
        queued.removeAll()
    }
}

@MainActor
struct SpokenReplyFlowTests {
    private let output = TestSpeaker()

    private func makeApp(enabled: Bool = true) throws -> (AppModel, SpokenReplies) {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let replies = SpokenReplies(synthesizer: output)
        let app = AppModel(defaults: defaults, replies: replies)
        #expect(!app.settings.speakReplies)
        var settings = app.settings
        settings.speakReplies = enabled
        app.updateSettings(settings)
        #expect(AppModel(defaults: defaults).settings.speakReplies == enabled)
        return (app, replies)
    }

    @Test func defaultIsSilent() async throws {
        let (app, replies) = try makeApp(enabled: false)
        app.record(.finished("Done."))
        await replies.preparation?.value
        app.record(.stopped("Timed out."))
        await replies.preparation?.value
        #expect(output.history.isEmpty)
    }

    @Test func speaksOnlyFinalTextAndRunStatus() async throws {
        let (app, replies) = try makeApp()
        app.record(.assistantText("First."))
        await replies.preparation?.value
        app.record(.finished("First. **Second!**"))
        await replies.preparation?.value
        #expect(output.history == ["First.", "Second!"])
        app.record(.stopped("Timed out."))
        await replies.preparation?.value
        #expect(output.active == "Timed out." && output.queued.isEmpty)
    }

    @Test(arguments: ["dictate", "stop", "disable", "reset", "hide", "escape", "takeover"])
    func bargeInClearsActiveAndQueuedSpeech(_ action: String) async throws {
        let (app, replies) = try makeApp()
        app.record(.finished("First. Second. Third."))
        await replies.preparation?.value
        #expect(output.active == "First." && output.queued == ["Second.", "Third."])
        switch action {
        case "dictate": app.beginListening(with: SpokenCorrection())
        case "stop": app.stop()
        case "disable":
            var settings = app.settings
            settings.speakReplies = false
            app.updateSettings(settings)
        case "reset": app.resetSession()
        case "hide": app.hidePanel()
        case "escape": app.escapePressed(at: 10); app.escapePressed(at: 10.5)
        case "takeover": app.record(.tookOver)
        default: Issue.record("Unknown action")
        }
        #expect(output.active == nil && output.queued.isEmpty)
        app.stopListening()
    }

    @Test func stopWinsDuringPreparationAndBetweenSentences() async throws {
        let (app, replies) = try makeApp()
        app.record(.finished("Discard me."))
        let pending = replies.preparation
        app.stop()
        await pending?.value
        #expect(output.history.isEmpty)

        output.onEnqueue = { [weak app] in app?.stop() }
        app.record(.finished("First. Second."))
        await replies.preparation?.value
        #expect(output.history == ["First."])
        #expect(output.active == nil && output.queued.isEmpty)
    }

    @Test func newPromptCorrectionAndDoubleEscapePreventLatePlayback() async throws {
        _ = NSApplication.shared
        let (app, replies) = try makeApp()
        app.record(.finished("Previous answer. Next sentence."))
        await replies.preparation?.value
        app.goal = "Wait"
        app.submit()
        #expect(output.active == nil && output.queued.isEmpty)
        // Cancel before the run task gets a chance to contact a provider.
        let source = SpokenCorrection()
        app.beginListening(with: source)
        #expect(app.isCorrecting)
        app.record(.finished("Do not transcribe this."))
        #expect(replies.preparation == nil)
        app.escapePressed(at: 10)
        app.escapePressed(at: 10.5)
        #expect(app.isStopping && !app.isListening)
        let deadline = ContinuousClock.now + .seconds(5)
        while app.isRunning {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        await replies.preparation?.value
        #expect(output.history == ["Previous answer.", "Next sentence."])
    }
}

@MainActor @Suite(.serialized)
struct VoiceTests {
    private func model() throws -> AppModel {
        AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    }

    private func reviewModel(_ provider: LoopbackProvider) async throws -> AppModel {
        _ = NSApplication.shared
        let app = try model()
        app.runAfterSpeaking = false
        var settings = app.settings
        settings.baseURL = try await provider.start()
        settings.allowedTools = ["wait", "get_ui_tree"]
        app.updateSettings(settings)
        return app
    }

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(arguments: ["kept", "edited", "removed", "changed", "retyped", "hide", "reset", "escape",
                      "stop", "new dictation", "switch to typing", "stale"])
    func reviewedDraftOnlyOffersTheOriginalCurrentPointer(_ scenario: String) async throws {
        let provider = try LoopbackProvider()
        let app = try await reviewModel(provider)
        defer { app.stop(); app.hidePanel(); provider.stop() }
        let cache = AXLiveCache(cachesUnobserved: true, focused: { (42, WindowID(tag: 1)) }, read: { _ in nil })
        let session = DictationPreload(cache: cache, now: { .now }, pointer: { .zero }, hitTest: { _, _, _ in
            PointerElement(role: "AXButton", subrole: nil, label: "Save", frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        })
        let source = SpokenCorrection()
        app.beginListening(with: source, session: session)
        source.onFinish?("Explain this one")
        #expect(!app.isRunning && !app.isListening && app.goal == "Explain this one")
        #expect(provider.requests.isEmpty && app.pending == nil)
        switch scenario {
        case "edited": app.goal = "Please explain this one."
        case "removed": app.goal = "Explain Save"
        case "changed": app.goal = "Explain that button"
        case "retyped":
            app.goal = ""
            app.goal = "Explain this one"
        case "hide": app.hidePanel()
        case "reset":
            app.resetSession()
            app.goal = "Explain this one"
        case "escape": app.escapePressed(at: 10)
        case "stop": app.stop()
        case "new dictation":
            let next = SpokenCorrection()
            app.beginListening(with: next)
            next.onFinish?("Cancel")
        case "switch to typing":
            app.beginListening(with: SpokenCorrection())
            app.toggleListening()
        case "stale": cache.invalidate(42)
        default: break
        }
        app.submit()
        try await until { app.pending != nil || !provider.requests.isEmpty }
        if scenario == "kept" || scenario == "edited" {
            #expect(app.pending?.action == .getUITree)
            #expect(provider.requests.isEmpty)
        } else {
            #expect(app.pending == nil)
            #expect(provider.requests.count == 1 && !provider.requests[0].contains("Pointer context"))
        }
        app.stop()
        try await until { !app.isRunning }
    }

    @Test func correctionArrowAcceptsLiteralCancellationWordsButAnAutomaticFinalCancels() async throws {
        let provider = try LoopbackProvider()
        let app = try await reviewModel(provider)
        defer { app.stop(); provider.stop() }
        app.goal = "Wait"
        app.submit()
        try await until { !provider.requests.isEmpty }
        for words in ["cancel", "stop", "never mind"] {
            let source = SpokenCorrection()
            app.beginListening(with: source)
            source.onFinish?(words)
            #expect(app.corrections.pending.isEmpty)
            let explicit = SpokenCorrection()
            app.beginListening(with: explicit)
            try await until { explicit.text != nil }
            explicit.text?(words)
            app.submitDictation()
            #expect(app.corrections.drain() == [words])
        }
        app.stop()
        try await until { !app.isRunning }
    }

    @Test func cancellationDisarmsLateResults() throws {
        let app = try model()
        #expect(app.runAfterSpeaking)
        for reason in ["stop", "typing", "hide", "reset"] {
            let source = SpokenCorrection()
            app.beginListening(with: source)
            let late = try #require(source.onFinish)
            switch reason {
            case "stop": app.stopListening()
            case "typing": app.toggleListening()
            case "hide": app.hidePanel()
            default: app.resetSession()
            }
            late("Open Calculator")
            #expect(!app.isListening && !app.isRunning && app.trail.isEmpty)
        }
    }

    @Test func silentFinalAndVoiceCancellationDoNotSubmitDraft() throws {
        let app = try model()
        app.goal = "Draft"
        for final in ["", "   ", "...", "Cancel.", "Never mind!", "Stop"] {
            let source = SpokenCorrection()
            app.beginListening(with: source)
            source.onFinish?(final)
            #expect(app.goal == "Draft")
            #expect(!app.isListening && !app.isRunning && app.trail.isEmpty)
        }
    }

    @Test func manualModeAndOldSession() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let app = AppModel(defaults: defaults)
        app.runAfterSpeaking = false
        #expect(!AppModel(defaults: defaults).runAfterSpeaking)
        app.goal = "Open"
        let old = SpokenCorrection()
        app.beginListening(with: old)
        let stale = try #require(old.onFinish)
        app.stopListening()
        let current = SpokenCorrection()
        app.beginListening(with: current)
        stale("Mail")
        #expect(app.isListening && app.goal == "Open")
        current.onFinish?("Calendar")
        #expect(!app.isListening && !app.isRunning && app.goal == "Open Calendar")
    }

    @Test func cancelledOrEmptyFinalRestoresTheVerbatimDraftAfterAPartial() async throws {
        let app = try model()
        let existingDraft = "  Plan the trip  \n"

        for automatic in [false, true] {
            app.runAfterSpeaking = automatic
            for final in ["Cancel.", "..."] {
                app.goal = existingDraft
                let source = SpokenCorrection()
                app.beginListening(with: source)
                for _ in 0..<100 where source.text == nil { await Task.yield() }
                let partial = try #require(source.text)
                partial("replace this text")
                #expect(app.goal == "Plan the trip replace this text")
                source.onFinish?(final)
                #expect(!app.isListening && !app.isRunning)
                #expect(app.goal == existingDraft)
            }
        }
    }

    @Test func recognitionErrorKeepsPartialUnsubmitted() async throws {
        let app = try model()
        let source = SpokenCorrection()
        app.beginListening(with: source)
        for _ in 0..<100 where source.text == nil { await Task.yield() }
        let partial = try #require(source.text)
        let fail = try #require(source.error)
        let late = try #require(source.onFinish)
        partial("Open Mail")
        #expect(app.goal == "Open Mail" && !app.isRunning)
        fail("Recognition stopped")
        late("Open Mail")
        #expect(!app.isListening && !app.isRunning && app.trail.isEmpty)
        #expect(app.notice == "Recognition stopped")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_VOICE_E2E"] == "1"))
    func finalTranscriptLaunchesCalculatorExactlyOnce() async throws {
        _ = NSApplication.shared
        let app = try model()
        app.showPanel()
        defer { app.hidePanel() }
        let source = SpokenCorrection()
        app.beginListening(with: source)
        for _ in 0..<100 where source.text == nil { await Task.yield() }
        let partial = try #require(source.text)
        partial("Can you open my calendar")
        #expect(!app.isRunning)
        let finish = try #require(source.onFinish)
        let previousPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let start = ContinuousClock.now
        finish("Can you please open my calculator?")
        #expect(app.isRunning && !app.isListening)
        finish("Open Calendar")
        for _ in 0..<200 where app.isRunning { try await Task.sleep(for: .milliseconds(25)) }
        print("Voice fixture final to verified Calculator focus", start.duration(to: .now))
        #expect(!app.isRunning)
        #expect(app.trail.filter { $0.kind == .call }.map(\.detail) == ["Calculator"])
        let front = try #require(NSWorkspace.shared.frontmostApplication)
        #expect(front.bundleIdentifier == "com.apple.calculator")
        let switched = previousPID != nil && previousPID != front.processIdentifier
        let evidence = switched ? "Finished — last verified change: the requested app came to the front."
            : "Finished — no observed change: no desktop action produced a verified UI change."
        #expect(app.trail.last?.detail == "Opened Calculator.\n" + evidence)
        finish("Open Calendar")
        #expect(!app.isRunning)
    }
}

extension VoiceTests {
    @Test func arrowVocabulary() {
        #expect(VoiceArrow.parse("Right and left, UP then down.") == [.right, .left, .up, .down])
        #expect(VoiceArrow.parse("left left") == [.left, .left])
        for invalid in ["", "left and", "and right", "left and and up", "open Mail", "stop left",
                        "left + right", "left then return", String(repeating: "up ", count: 9)] {
            #expect(VoiceArrow.parse(invalid) == nil)
        }
        var endpoint = SpeechEndpoint(silenceMilliseconds: 350)
        endpoint.receivedTranscript("left")
        let early = endpoint.append(rms: 0, duration: 0.25)
        let finished = endpoint.append(rms: 0, duration: 0.15)
        #expect(!early && finished)
    }

    @Test func arrowSession() async throws {
        let app = try model()
        app.goal = "Keep this draft"
        var sources = [SpokenCorrection]()
        var sent = [VoiceArrow]()
        app.beginArrows(name: "Preview", current: { true }, send: { sent.append($0); return true }) {
            let source = SpokenCorrection()
            sources.append(source)
            return source
        }
        defer { app.stopListening() }
        let first = try #require(sources.first)
        for _ in 0..<100 where first.text == nil { await Task.yield() }
        try #require(first.text != nil)
        first.text?("left")
        #expect(sent.isEmpty)
        let late = try #require(first.onFinish)
        late("right and left")
        late("up")
        for _ in 0..<100 where sources.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sent == [.right, .left])
        #expect(sources.count == 2)
        sources.last?.onFinish?("up and delete")
        #expect(sent == [.right, .left])
        sources.last?.onFinish?("down")
        for _ in 0..<100 where sources.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sent == [.right, .left, .down])
        let last = try #require(sources.last?.onFinish)
        last("Stop!")
        last("right")
        #expect(!app.isListening && !app.isRunning && app.arrowApp == nil)
        #expect(sent.count == 3 && app.goal == "Keep this draft")
    }

    @Test func arrowRestrictionsAndInterruption() async throws {
        let app = try model()
        let source = SpokenCorrection()
        var count = 0
        func begin() {
            app.beginArrows(name: "Test", current: { true }, send: { _ in
                count += 1
                return count == 1
            }, makeSource: { source })
        }
        app.guideOnly = true
        begin()
        #expect(!app.isListening && app.arrowApp == nil)
        app.guideOnly = false
        begin()
        source.onFinish?("left right up")
        for _ in 0..<100 where app.isListening || app.arrowApp != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(count == 2 && !app.isListening && app.arrowApp == nil && app.notice != nil)
        begin()
        let late = try #require(source.onFinish)
        count = 0
        late("left right")
        for _ in 0..<100 where count == 0 { await Task.yield() }
        app.hidePanel()
        late("up")
        try await Task.sleep(for: .milliseconds(120))
        #expect(count == 1 && !app.isListening && app.arrowApp == nil)
    }

    @Test func arrowEscapeInterruptsMidSequence() async throws {
        let app = try model()
        let source = SpokenCorrection()
        var sent = [VoiceArrow]()
        app.beginArrows(name: "Test", current: { true }, send: { sent.append($0); return true }, makeSource: { source })
        source.onFinish?("left right up down")
        for _ in 0..<100 where sent.isEmpty { await Task.yield() }
        app.escapePressed(at: 10)
        try await Task.sleep(for: .milliseconds(120))
        #expect(sent.count == 1 && !app.isListening && app.arrowApp == nil)
    }
}
