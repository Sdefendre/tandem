import AppKit
import SwiftUI
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
private final class TestField: ClipDestination {
    let name = "Disposable editor"
    var inserted: [String] = []
    func insert(_ text: String) -> Bool {
        inserted.append(text)
        return true
    }
}

@MainActor @Suite(.serialized)
struct LauncherTests {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private let apps = ["Calculator", "Calendar", "Visual Studio Code", "Code", "Chrome"].map {
        Destination(url: URL(filePath: "/Applications/\($0).app"), name: $0, bundleID: "test." + $0)
    }

    @Test func scoresAndPreferences() {
        let launcher = Launcher(defaults: defaults, apps: apps)
        #expect(launcher.ranked("vsc").map(\.name) == ["Visual Studio Code"])
        launcher.opened(apps[1])
        #expect(launcher.ranked("CAL").first == apps[1])
        launcher.toggleFavorite(apps[0])
        launcher.toggleFavorite(apps[2])
        let fresh = Launcher(defaults: defaults, apps: apps)
        #expect(fresh.ranked("cal").first == apps[0])
        #expect(fresh.ranked("code").first == apps[3])
        #expect(fresh.uses[apps[1].id] == 1)
        fresh.resetRanking()
        #expect(Launcher(defaults: defaults).uses.isEmpty)
        #expect(fresh.favorites.count == 2)
    }

    @Test func preciseLaunchAndExplicitChoices() async throws {
        let launcher = Launcher(defaults: defaults, apps: apps)
        let settings = AgentSettings()
        guard case .app(let app) = await launcher.match("Can you launch my Chrome app?", settings: settings)
        else { Issue.record("Missing installed app"); return }
        #expect(app == apps[4])
        for name in ["open cal", "switch to vsc"] {
            guard case .choose(let list) = await launcher.match(name, settings: settings)
            else { Issue.record("Missing selection"); return }
            #expect(!list.isEmpty)
            var calls = 0
            let ok = await launcher.run(.choose(list), settings: settings, target: nil,
                choose: { _ in nil }, review: { _, _, _ in false }, event: { if case .call = $0 { calls += 1 } })
            #expect(!ok && calls == 0)
        }
        for name in ["open /tmp/Example.app", "open Code and Mail", "don't open Chrome", "open Code --flag"] {
            let match = await launcher.match(name, settings: settings)
            #expect(match == nil)
        }
    }

    @Test func guideBlocksChanges() async {
        let launcher = Launcher(defaults: defaults, apps: apps)
        let routine = Routine(name: "Work", steps: apps)
        #expect(launcher.save(routine))
        var settings = AgentSettings()
        settings.allowedTools = AgentSettings.readOnlyTools
        for action in [QuickAction.app(apps[0]), .choose(apps), .routine(routine), .folder("Downloads"), .paste(UUID())] {
            let ok = await launcher.run(action, settings: settings, target: nil,
                choose: { _ in Issue.record("Unexpected choice"); return nil },
                review: { _, _, _ in Issue.record("Unexpected review"); return true },
                event: { if case .call = $0 { Issue.record("Unexpected action") } })
            #expect(!ok)
        }
    }

    @Test func localMathAndFolders() async {
        #expect(QuickMath.evaluate("what is 12 times 4") == "48")
        #expect(QuickMath.evaluate("22.5 / 3") == "7.5")
        #expect(QuickMath.evaluate("1/0") == "Cannot divide by zero.")
        #expect(QuickMath.evaluate("32 f to c") == "0 c")
        #expect(QuickMath.evaluate("convert 5 miles to km") == "8.04672 km")
        #expect(QuickMath.evaluate("45 kg to km") == nil)
        for apostrophe in ["'", "\u{2019}"] { // macOS can type or paste either one.
            #expect(QuickMath.evaluate("what\(apostrophe)s 18 times 4") == "72")
        }
        // Never round a large whole result without saying so, or show a negative zero.
        #expect(QuickMath.evaluate("999999 * 9999999") == "9999989000001")
        #expect(QuickMath.evaluate("9999999999999 + 1") == "10000000000000")
        #expect(QuickMath.evaluate("1234567890123.5 + 1") == "1234567890124.5")
        #expect(QuickMath.evaluate("-0 * 5") == "0")
        #expect(QuickMath.evaluate("0.1 + 0.2") == "0.3")
        #expect(QuickMath.evaluate("10 / 3") == "3.33333333333")
        #expect(QuickMath.evaluate("2+3 and open Mail") == nil)
        let launcher = Launcher(defaults: defaults)
        guard case .folder("downloads") = await launcher.match("Open my downloads.", settings: AgentSettings())
        else { Issue.record("Missing folder command"); return }
        guard case .answer("22") = await launcher.match("What\u{2019}s 18 plus 4?", settings: AgentSettings())
        else { Issue.record("Curly apostrophe missed the local answer"); return }
        // Voice dictation ends commands with a typographic ellipsis. It is punctuation,
        // not part of the command, so the launcher shortcuts must still match.
        guard case .show(false) = await launcher.match("show launcher\u{2026}", settings: AgentSettings())
        else { Issue.record("Ellipsis missed the launcher shortcut"); return }
        guard case .show(true) = await launcher.match("open clipboard history\u{2026}", settings: AgentSettings())
        else { Issue.record("Ellipsis missed the clipboard shortcut"); return }
        guard case .unavailable = await launcher.match("Paste the last thing I copied\u{2026}", settings: AgentSettings())
        else { Issue.record("Ellipsis missed the clipboard recall command"); return }
    }

    @Test func explicitRoutineNameTakesPrecedence() async {
        let launcher = Launcher(defaults: defaults, apps: apps)
        #expect(launcher.save(Routine(name: "Routine Coding", steps: [apps[0]])))
        #expect(launcher.save(Routine(name: "Coding", steps: [apps[1]])))
        guard case .routine(let selected) = await launcher.match("Run routine coding", settings: AgentSettings())
        else { Issue.record("Missing routine"); return }
        #expect(selected.name == "Coding")
    }

    @Test func correctionInterruptsAnApprovedRoutine() async throws {
        let launcher = Launcher(defaults: defaults, apps: [])
        let temp = FileManager.default.temporaryDirectory
        let folder = try #require(Destination.read(temp, allowFolder: true))
        let routine = Routine(name: "Folders", steps: [folder, folder])
        #expect(launcher.save(routine))
        var opened = [String]()
        let success = await launcher.run(.routine(routine), settings: AgentSettings(), target: nil,
            superseded: { !opened.isEmpty }, openFolder: { opened.append($0); return true },
            choose: { _ in nil }, review: { _, _, _ in true }, event: { _ in })
        #expect(!success)
        #expect(opened == [folder.id])
    }

    @Test func routineValidationAndRejection() async throws {
        let launcher = Launcher(defaults: defaults, apps: apps)
        var draft = Routine(name: " Coding ", steps: [apps[3], apps[1]])
        #expect(launcher.save(draft))
        #expect(!launcher.save(Routine(name: "CODING", steps: apps)))
        #expect(!launcher.save(Routine(name: "empty")))
        #expect(!launcher.save(Routine(name: "script;", steps: apps)))
        let restored = Launcher(defaults: defaults, apps: apps)
        guard case .routine(let routine) = await restored.match("Start coding!", settings: AgentSettings())
        else { Issue.record("Missing routine"); return }
        #expect(routine.steps == draft.steps)
        var reviews = 0
        let ok = await restored.run(.routine(routine), settings: AgentSettings(), target: nil, choose: { _ in nil },
            review: { _, _, plan in reviews += 1; #expect(plan == routine); return false },
            event: { if case .call = $0 { Issue.record("Ran after decline") } })
        #expect(!ok && reviews == 1 && restored.uses.isEmpty)
        draft.steps.reverse()
        #expect(restored.save(draft))
        #expect(restored.routines.count == 1 && restored.routines.first?.steps == draft.steps)
        restored.remove(draft.id)
        #expect(Launcher(defaults: defaults).routines.isEmpty)
    }

    @Test func clipPrivacyAndLimits() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clips = ClipHistory(defaults: defaults, board: board)
        func copy(_ text: String, type: String? = nil) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if let type { item.setString("", forType: .init(type)) }
            board.writeObjects([item])
            clips.poll()
        }
        copy("before opt-in")
        clips.setEnabled(true)
        clips.poll()
        #expect(clips.entries.isEmpty)
        copy("concealed", type: "org.nspasteboard.ConcealedType")
        copy("transient", type: "org.nspasteboard.TransientType")
        copy("sk-" + String(repeating: "x", count: 32))
        copy(String(repeating: "a", count: 8193))
        #expect(clips.entries.isEmpty)
        for i in 1...24 { copy("fixture \(i)") }
        copy("fixture 22")
        #expect(clips.entries.count == 20)
        #expect(clips.entries.prefix(2).map(\.text) == ["fixture 22", "fixture 24"])
        #expect(ClipHistory.position("paste the second-to-last thing i copied") == 2)
        #expect(ClipHistory.position("paste clip three") == 3)
        #expect(ClipHistory.position("paste") == nil)
        #expect(ClipHistory(defaults: defaults, board: board).entries.isEmpty)
        clips.clear()
        clips.poll()
        #expect(clips.entries.isEmpty)
        copy("fixture")
        clips.setEnabled(false)
        #expect(clips.entries.isEmpty)
    }

    @Test func pasteIsBoundToReviewedEntry() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let launcher = Launcher(defaults: defaults, board: board)
        launcher.clips.setEnabled(true)
        defer { launcher.clips.setEnabled(false) }
        for text in ["private fixture", "newer"] {
            board.clearContents()
            board.setString(text, forType: .string)
            launcher.clips.poll()
        }
        let field = TestField()
        let command = await launcher.match("Paste the second-to-last thing I copied.", settings: AgentSettings())
        let action = try #require(command)
        for decision in ["deny", "allow", "clear"] {
            var events = ""
            let ok = await launcher.run(action, settings: AgentSettings(), target: 1, capture: { _ in field },
                choose: { _ in nil }, review: { request, _, _ in
                    #expect(request == .typeText("private fixture"))
                    if decision == "clear" { launcher.clips.clear() }
                    return decision != "deny"
                }, event: { events += String(describing: $0) })
            #expect(ok == (decision == "allow"))
            #expect(!events.contains("private fixture"))
        }
        #expect(field.inserted == ["private fixture"])
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func typedAndSpokenRequestsWorkOffline() async throws {
        _ = NSApplication.shared
        let app = AppModel(defaults: defaults)
        defer { app.stop(); app.hidePanel() }
        var settings = app.settings
        settings.baseURL = "invalid"
        app.updateSettings(settings)
        app.goal = "12 * 8"
        app.submit()
        try await until { !app.isRunning }
        #expect(app.trail.last?.detail == "96")
        let speech = SpokenCorrection()
        app.beginListening(with: speech)
        try await until { speech.text != nil }
        speech.onFinish?("What is 18 plus 4?")
        try await until { !app.isRunning }
        #expect(app.trail.last?.detail == "22")
        #expect(app.notice == nil)
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_LAUNCHER_E2E"] == "1"))
    func catalogChoiceAndRoutine() async throws {
        _ = NSApplication.shared
        let app = AppModel(defaults: defaults)
        defer { app.stop(); app.hidePanel() }
        app.launcher.refresh()
        try await until { !app.launcher.scanning }
        let calculator = try #require(app.launcher.apps.first { $0.bundleID == "com.apple.calculator" })
        let calendar = try #require(app.launcher.apps.first { $0.bundleID == "com.apple.iCal" })
        #expect(app.launcher.apps.count > 21)
        print("Catalog size", app.launcher.apps.count)
        app.showPanel()
        app.goal = "Open cal"
        app.submit()
        try await until { app.choice.active || !app.isRunning }
        let index = try #require(app.choice.items.firstIndex { $0.label == calculator.name })
        let speech = SpokenCorrection()
        app.beginListening(with: speech)
        try await until { speech.text != nil }
        speech.onFinish?("number \(index + 1)")
        try await until { !app.isRunning }
        #expect(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == calculator.bundleID)
        #expect(app.launcher.uses[calculator.id] == 1)
        #expect(app.launcher.save(Routine(name: "Fixture", steps: [calendar])))
        for stop in [false, true] {
            app.goal = "Start fixture"
            app.submit()
            try await until { app.pending != nil || !app.isRunning }
            let pending = try #require(app.pending)
            #expect(pending.arguments.contains(calendar.id))
            if stop { app.stop() } else { app.resolveApproval(false, id: pending.id) }
            try await until { !app.isRunning }
            #expect(app.launcher.uses[calendar.id] == nil)
            #expect(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == calculator.bundleID)
        }
        // With a test-only review callback, open a disposable directory then return to Calculator.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = try #require(Destination.read(folder, allowFolder: true))
        let sequence = Routine(name: "Sequence", steps: [destination, calculator])
        #expect(app.launcher.save(sequence))
        var actions: [String] = []
        let success = await app.launcher.run(.routine(sequence), settings: app.settings, target: nil,
            choose: { _ in nil }, review: { _, _, plan in plan == sequence },
            event: { if case .call(let action) = $0 { actions.append(action.name) } })
        #expect(success && actions == ["open_folder", "open_app"])
        #expect(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == calculator.bundleID)
        #expect(app.launcher.uses[calculator.id] == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"] != nil))
    func renderLauncher() async throws {
        _ = NSApplication.shared
        let directory = try #require(ProcessInfo.processInfo.environment["TANDEM_RENDER_EVIDENCE"])
        let app = AppModel(defaults: defaults)
        app.showPanel()
        defer { app.hidePanel() }
        app.toggleLauncher()
        try await until { !app.launcher.scanning }
        let calculator = try #require(app.launcher.apps.first { $0.bundleID == "com.apple.calculator" })
        app.launcher.toggleFavorite(calculator)
        app.launcher.query = "cal"
        let results = LauncherView(model: app, launcher: app.launcher).results
        #expect(results.first?.title == calculator.name)
        #expect(!results.contains { $0.title == "Downloads" })
        try await Task.sleep(for: .milliseconds(650))
        let view = try #require(app.panel.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(filePath: directory).appending(path: "launcher.png")
        try rep.representation(using: .png, properties: [:])?.write(to: url)
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: app.panel.windowNumber,
            context: nil, characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
        app.panel.sendEvent(down)
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.launcher.selection == 1)
        app.launcher.query = "calcu"
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.launcher.selection == 0)
        app.toggleLauncher()
        app.goal = "Show clipboard history"
        app.submit()
        try await until { !app.isRunning }
        #expect(app.launcher.visible && app.launcher.showingClips)
        #expect(!app.launcher.clips.enabled)
        app.showLauncherSettings()
        try await Task.sleep(for: .milliseconds(450))
        let window = try #require(NSApp.windows.first { $0.title == "Tandem Launcher" })
        defer { window.close() }
        let settings = try #require(window.contentView)
        let image = try #require(settings.bitmapImageRepForCachingDisplay(in: settings.bounds))
        settings.cacheDisplay(in: settings.bounds, to: image)
        try image.representation(using: .png, properties: [:])?
            .write(to: URL(filePath: directory).appending(path: "launcher-settings.png"))
    }
}
