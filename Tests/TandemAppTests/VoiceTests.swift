import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
private final class TestSpeech: SpeechTranscriber {
    var onFinish: (@MainActor (String) -> Void)?
    var text: (@MainActor @Sendable (String) -> Void)?
    var error: (@MainActor @Sendable (String) -> Void)?
    func start(onText: @escaping @MainActor @Sendable (String) -> Void,
               onError: @escaping @MainActor @Sendable (String) -> Void) async throws {
        text = onText
        error = onError
    }
    func stop() {}
}

@MainActor @Suite(.serialized)
struct VoiceTests {
    private func model() throws -> AppModel {
        AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    }

    @Test func cancellationDisarmsLateResults() throws {
        let app = try model()
        #expect(app.runAfterSpeaking)
        for reason in ["stop", "typing", "hide", "reset"] {
            let source = TestSpeech()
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
            let source = TestSpeech()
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
        let old = TestSpeech()
        app.beginListening(with: old)
        let stale = try #require(old.onFinish)
        app.stopListening()
        let current = TestSpeech()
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
                let source = TestSpeech()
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
        let source = TestSpeech()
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
        let source = TestSpeech()
        app.beginListening(with: source)
        for _ in 0..<100 where source.text == nil { await Task.yield() }
        let partial = try #require(source.text)
        partial("Can you open my calendar")
        #expect(!app.isRunning)
        let finish = try #require(source.onFinish)
        let start = ContinuousClock.now
        finish("Can you please open my calculator?")
        #expect(app.isRunning && !app.isListening)
        finish("Open Calendar")
        for _ in 0..<200 where app.isRunning { try await Task.sleep(for: .milliseconds(25)) }
        print("Voice fixture final to verified Calculator focus", start.duration(to: .now))
        #expect(!app.isRunning)
        #expect(app.trail.filter { $0.kind == .call }.map(\.detail) == ["Calculator"])
        #expect(app.trail.last?.detail == "Opened Calculator.")
        #expect(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.calculator")
        finish("Open Calendar")
        #expect(!app.isRunning)
    }
}
