import AppKit
import Testing
@testable import TandemApp

@MainActor @Suite(.serialized)
struct PermissionTests {
    @Test(arguments: [Permission.accessibility, .screenRecording])
    func failedPreflightDoesNotMeanNeverRequested(_ permission: Permission) async {
        var current = Permission.Status.needsAccess
        var prompts: [Permission] = []
        let requests = PermissionRequests(read: { _ in current }, prompt: { prompts.append($0) })
        #expect(requests.status(for: permission).canRequest)
        await requests.request(permission)
        #expect(requests.status(for: permission) == .checkSettings)
        #expect(requests.status(for: permission).canOpenSettings)
        await requests.request(permission)
        #expect(prompts == [permission])

        // An external grant and later revocation must override any remembered attempt.
        current = .granted
        #expect(requests.status(for: permission) == .granted)
        current = .needsAccess
        #expect(requests.status(for: permission) == .checkSettings)
    }

    @Test func onlyOnePromptAtATimeAndGrantsAreIndependent() async {
        var states: [Permission: Permission.Status] = [.speech: .notRequested, .microphone: .notRequested]
        var prompts: [Permission] = []
        var clickAgain: (@MainActor () async -> Void)?
        let requests = PermissionRequests(read: { states[$0] ?? .needsAccess }) { permission in
            prompts.append(permission)
            if prompts.count == 1 { await clickAgain?() }
            states[permission] = permission == .microphone ? .denied : .granted
        }
        clickAgain = { [weak requests] in
            #expect(requests?.pending == .microphone)
            await requests?.request(.microphone)
            await requests?.request(.speech)
        }
        await requests.request(.microphone)
        #expect(prompts == [.microphone])
        #expect(requests.pending == nil)
        #expect(requests.status(for: .microphone) == .denied)
        #expect(requests.status(for: .microphone).canOpenSettings)
        await requests.request(.speech)
        #expect(requests.status(for: .speech) == .granted)
        #expect(prompts == [.microphone, .speech])
    }

    @Test func staleButtonNeverPromptsForAnIneligibleState() async {
        var current = Permission.Status.notRequested
        let requests = PermissionRequests(read: { _ in current }) { _ in Issue.record("Unexpected prompt") }
        #expect(requests.status(for: .speech).canRequest)
        for state in [Permission.Status.granted, .denied, .restricted, .unavailable] {
            current = state
            await requests.request(.speech)
            #expect(requests.status(for: .speech).canOpenSettings == (state == .denied))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"] != nil))
    func renderPermissionsAndContinue() async throws {
        _ = NSApplication.shared
        let directory = try #require(ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"])
        let host = WindowHost()
        var states: [Permission: Permission.Status] = [.microphone: .notRequested, .speech: .notRequested]
        var checked = Set<Permission>()
        let requests = PermissionRequests(read: { permission in
            checked.insert(permission)
            return states[permission] ?? .needsAccess
        }, prompt: { _ in })
        host.show("sample", title: "Tandem Setup Test") {
            PermissionsView(requests: requests, appURL: URL(filePath: "/Applications/Tandem.app")) {}
        }
        defer { host.close("sample") }
        let window = try #require(NSApp.windows.first { $0.title == "Tandem Setup Test" })
        let view = try #require(window.contentView)
        @discardableResult func save(_ name: String) throws -> Data {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory).appending(path: name + ".png"))
            return png
        }
        try await Task.sleep(for: .milliseconds(450))
        try save("permissions")
        await requests.request(.screenRecording)
        states[.microphone] = .denied
        states[.speech] = .restricted
        try await Task.sleep(for: .milliseconds(1250))
        let before = try save("permissions-settings")
        // Simulate a grant in System Settings. Nothing observable changes inside Tandem.
        checked.removeAll()
        for permission in Permission.allCases { states[permission] = .granted }
        let deadline = ContinuousClock.now + .seconds(4)
        while checked.count < Permission.allCases.count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(checked == Set(Permission.allCases))
        try await Task.sleep(for: .milliseconds(250))
        let after = try save("permissions-granted")
        #expect(before != after, "The window must redraw when access changes outside Tandem.")
        host.close("sample")

        let app = AppModel(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { app.hidePanel() }
        app.showPermissions()
        let setup = try #require(NSApp.windows.first { $0.title == "Tandem Permissions" && $0.isVisible })
        app.openPanelFromPermissions()
        #expect(!setup.isVisible)
        #expect(app.panel.isVisible)
        #expect(!app.isListening && !app.isRunning)
        app.goal = "18 times 4"
        app.submit()
        let finishBy = ContinuousClock.now + .seconds(5)
        while app.isRunning && ContinuousClock.now < finishBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(app.trail.last?.kind == .finished)
        #expect(app.trail.last?.detail == "72")
    }
}
