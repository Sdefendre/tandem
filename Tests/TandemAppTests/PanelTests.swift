import AppKit
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
@Suite(.serialized)
struct PanelTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_HIGHLIGHT_E2E"] == "1"))
    func staleFadeCannotDismissTheReplacementHighlight() throws {
        _ = NSApplication.shared
        let callout = Callout()
        defer { callout.hide() }
        let screen = try #require(NSScreen.screens.first)
        let point = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        callout.show(at: point, summary: "First")
        let first = try #require(callout.panel)
        callout.show(at: point, summary: "Second")
        let second = try #require(callout.panel)
        callout.hide(ifCurrent: first)
        #expect(!first.isVisible && second.isVisible)
        callout.hide(ifCurrent: second)
        #expect(!second.isVisible)
    }

    @Test func finishedEvidenceReplacesTheStreamedAnswer() throws {
        let app = AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        let summary = "Saved.\nFinished — last verified change: 1 change (1 title); text withheld pending approval"
        app.record(.assistantText("Saved."))
        app.record(.call(.done("Saved.")))
        app.record(.finished(summary))
        #expect(app.trail.map(\.detail) == [summary])
        #expect(app.trail.last?.kind == .finished)
    }

    @Test func pointerTakeover() {
        #expect(!Input.pointerMoved(from: .zero, to: CGPoint(x: 1, y: -1)))
        #expect(Input.pointerMoved(from: .zero, to: CGPoint(x: 6, y: 6)))
    }

    @Test func guideRestrictsExecution() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let app = AppModel(defaults: defaults)
        app.guideOnly = true
        #expect(app.runSettings.permits("highlight"))
        #expect(app.runSettings.permits("annotate"))
        #expect(app.runSettings.permits("clear_annotations"))
        #expect(app.runSettings.permits("get_ui_tree"))
        for tool in ["press", "type_text", "open_app", "create_note", "click_at", "run_applescript", "set_value", "key_combo"] {
            #expect(!app.runSettings.permits(tool))
        }
        app.guideOnly = false
        #expect(app.runSettings.permits("press"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LOCAL_E2E"] == "1"))
    func localShortcutReachesReviewWithoutProviderSetup() async throws {
        _ = NSApplication.shared
        let app = AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        var settings = TandemCore.Settings()
        settings.baseURL = "https://\(UUID().uuidString).invalid/v1"
        settings.allowedTools = ["key_combo"]
        app.updateSettings(settings)
        defer {
            app.stop()
            app.hidePanel()
            app.resetSession()
        }
        app.goal = "copy"
        app.submit()
        let deadline = ContinuousClock.now + .seconds(3)
        while app.isRunning, app.pending == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(app.pending?.action == .keyCombo("cmd+c"))
        app.resolveApproval(false)
        while app.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!app.isRunning)
        #expect(app.trail.last?.detail == "Approval declined.")
        #expect(app.notice == nil)
        app.hidePanel()
        #expect(!app.panel.isVisible)

        // Guide forbids this local action. A missing provider key must not let it run or lose the draft.
        app.guideOnly = true
        let draft = "  copy  "
        app.goal = draft
        app.submit()
        let fallbackDeadline = ContinuousClock.now + .seconds(3)
        while app.isRunning, ContinuousClock.now < fallbackDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!app.isRunning && app.pending == nil)
        #expect(app.goal == draft)
        #expect(app.notice?.contains("No API key") == true)
        #expect(!app.trail.contains { $0.kind == .call })
        NSApp.windows.first { $0.title == "Tandem Settings" }?.close()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LOCAL_E2E"] == "1"))
    func localPanel() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var settings = TandemCore.Settings()
        settings.allowedTools = ["list_apps"]
        settings.timeoutSeconds = 30
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        let app = AppModel(defaults: defaults)
        app.showPanel()
        defer { app.hidePanel() }
        #expect(app.panel.isVisible)
        app.goal = "Call list_apps alone. Is Finder running? Report only Finder's status."
        app.submit()
        #expect(app.isRunning)
        while app.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(app.trail.contains { $0.kind == .success && $0.title == "list_apps succeeded" })
        #expect(app.trail.last?.kind == .finished)
        #expect(app.trail.last?.detail.localizedCaseInsensitiveContains("Finder") == true)
        #expect(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty == false)
        if let path = ProcessInfo.processInfo.environment["TANDEM_PANEL_EVIDENCE"] {
            try await Task.sleep(for: .milliseconds(400))
            let view = try #require(app.panel.contentView)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        app.goal = "Call list_apps again. Report the same application's status by name."
        app.submit()
        while app.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(app.trail.last?.kind == .finished)
        #expect(app.trail.last?.detail.localizedCaseInsensitiveContains("Finder") == true)
        #expect(app.trail.contains { $0.kind == .success && $0.title == "list_apps succeeded" })
        app.goal = "Check again."
        app.submit()
        app.stop()
        while app.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.trail.last?.kind == .stopped)
        app.resetSession()
        #expect(app.trail.isEmpty)
        #expect(app.goal.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LOCAL_E2E"] == "1"))
    func createDisposableNote() async {
        // Revealing the note in Finder can end SwiftPM's AppKit test host with status zero.
        // Isolate that handoff and accept only an explicit exit after verification and cleanup.
        await #expect(processExitsWith: .exitCode(42)) {
            try await PanelTests.verifyDisposableNote()
            exit(42)
        }
    }

    private static func verifyDisposableNote() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var settings = TandemCore.Settings()
        settings.allowedTools = ["create_note"]
        settings.maxSteps = 3
        settings.timeoutSeconds = 30
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        let app = AppModel(defaults: defaults)
        let folder = FileManager.default.temporaryDirectory
        func files() throws -> Set<URL> {
            Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("Tandem-") && $0.pathExtension == "txt" })
        }
        let before = try files()
        let marker = "Tandem local check " + String(UUID().uuidString.prefix(6))
        app.showPanel()
        defer { app.hidePanel() }
        app.goal = "Create one temporary note with the exact text '\(marker)' using create_note once. Then finish."
        app.submit()
        while app.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        if app.trail.last?.kind == .stopped { print("Note run stopped", app.trail.map(\.title), app.trail.last?.detail ?? "") }
        let matches = try files().subtracting(before).filter { (try? String(contentsOf: $0, encoding: .utf8)) == marker }
        for file in matches { try FileManager.default.removeItem(at: file) }
        try #require(matches.count == 1)
        try #require(app.trail.filter { $0.kind == .success && $0.title == "create_note succeeded" }.count == 1)
        try #require(app.trail.last?.kind == .finished)
    }
}
