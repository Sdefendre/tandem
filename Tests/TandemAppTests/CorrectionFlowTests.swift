import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
private final class SpokenCorrection: SpeechTranscriber {
    var onFinish: (@MainActor (String) -> Void)?
    var text: (@MainActor @Sendable (String) -> Void)?
    func start(onText: @escaping @MainActor @Sendable (String) -> Void,
               onError: @escaping @MainActor @Sendable (String) -> Void) async throws {
        text = onText
    }
    func stop() {}
}

/// Drives the real panel model, run loop and chat planner against a loopback provider.
/// The only tool offered is `wait`, so no run can change the desktop.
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

    private func finishStopped() async throws {
        app.stop()
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.kind == .stopped)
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
        #expect(app.trail.map(\.title).suffix(4) == ["wait", "wait succeeded", "Correction applied", "Correction applied"])
        #expect(app.trail.filter { $0.kind == .correction }.map(\.detail)
            == ["Use the March report instead", "and keep the window open"])
        #expect(!app.trail.contains { $0.kind == .stopped })
        try await finishStopped()
    }

    @Test func stopDiscardsQueuedCorrections() async throws {
        try await startRun()
        speak("Open the other folder")
        let draft = SpokenCorrection()
        app.beginListening(with: draft)
        app.stop()
        #expect(app.corrections.pending.isEmpty && !app.isListening)
        draft.onFinish?("This arrives too late")
        try await until { !app.isRunning }
        provider.stop()
        #expect(app.trail.last?.detail == "Cancelled.")
        #expect(!app.trail.contains { $0.kind == .correction })
        #expect(app.goal.isEmpty && app.notice == nil)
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
