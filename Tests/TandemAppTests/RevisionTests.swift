import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
@Suite(.serialized)
struct RevisionTests {
    /// A real local run proves that Stop and revise returns a draft only after cancellation
    /// completes. The test is opt-in because it uses the developer's local model endpoint.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LOCAL_E2E"] == "1"))
    func stoppedTaskBecomesEditableDraftWithoutReplay() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var settings = TandemCore.Settings()
        settings.allowedTools = ["list_apps"]
        settings.timeoutSeconds = 30
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        let app = AppModel(defaults: defaults)
        app.showPanel()
        defer { app.hidePanel() }

        let request = "Call list_apps once, then report the result."
        app.goal = request
        app.submit()
        #expect(app.isRunning)
        app.stopAndRevise()
        while app.isRunning { try await Task.sleep(for: .milliseconds(25)) }

        #expect(app.goal == request)
        #expect(app.revisionContext?.contains("Some actions may already have run") == true)
        #expect(app.notice == app.revisionContext)
        #expect(!app.isRunning)
        #expect(app.pending == nil)
        #expect(app.trail.contains { $0.kind == .stopped })

        // A returned draft never replays automatically after cancellation.
        try await Task.sleep(for: .milliseconds(150))
        #expect(!app.isRunning)
    }
}
