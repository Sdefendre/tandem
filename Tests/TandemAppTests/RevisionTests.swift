import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
@Suite(.serialized)
struct RevisionTests {
    @Test(arguments: [false, true])
    func stoppedTaskBecomesEditableDraftWithoutReplay(inFlight: Bool) async throws {
        _ = NSApplication.shared
        let provider = try LoopbackProvider()
        defer { provider.stop() }
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var settings = TandemCore.Settings()
        settings.baseURL = try await provider.start()
        settings.allowedTools = ["list_apps"]
        settings.timeoutSeconds = 30
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        let app = AppModel(defaults: defaults)
        defer { app.stop(); app.hidePanel() }

        let request = "Call list_apps once, then report the result."
        app.goal = request
        app.submit()
        #expect(app.isRunning)
        let deadline = ContinuousClock.now + .seconds(10)
        if inFlight {
            while provider.requests.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(provider.requests.count == 1)
        }
        app.stopAndRevise()
        while app.isRunning {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(app.goal == request)
        #expect(app.notice?.contains("Some actions may already have run") == true)
        #expect(app.pending == nil)
        #expect(app.trail.contains { $0.kind == .stopped })

        // A returned draft never replays automatically after cancellation.
        try await Task.sleep(for: .milliseconds(150))
        #expect(!app.isRunning)
        #expect(provider.requests.count == (inFlight ? 1 : 0))
    }
}
