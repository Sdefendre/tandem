import Foundation
import Testing
@testable import TandemCore

@MainActor
private func router(apps: [String] = ["Safari", "Notes"],
                    window: AXLiveCache.Snapshot? = nil) -> LocalCommandRouter {
    LocalCommandRouter(resolveApp: { name in apps.first { $0.caseInsensitiveCompare(name) == .orderedSame } },
                       frontWindow: { window })
}

@MainActor
private final class Recorder: Executor {
    var target = "Safari (1)"
    var executed = [Action]()
    var prompts = [String]()
    var stopped = ""
    var result = ActionResult("ok")

    func context(for action: Action) -> String { target }
    func execute(_ action: Action) async throws -> ActionResult {
        executed.append(action)
        return result
    }

    func run(_ action: Action, settings: Settings = Settings(), approve: Bool = false) async -> Bool {
        await AgentLoop.run(planner: LocalFastPathPlanner(action), executor: self, settings: settings,
                            onEvent: { if case .stopped(let reason) = $0 { self.stopped = reason } },
                            confirm: { _, reason, _ in self.prompts.append(reason); return approve })
    }
}

@MainActor
struct LocalCommandRouterTests {
    @Test func localShortcutsSkipProviderLookupButRestrictedAndUnmatchedGoalsCannot() async {
        var settings = Settings()
        settings.allowedTools = ["key_combo"]
        var lookups = 0
        var reviewed = [Action]()
        var stops = [String]()
        defer { Agent.resetLocalHistory() }
        func submit(_ goal: String) async -> Bool {
            await Agent.run(goal: goal, settings: settings, providerKey: {
                lookups += 1
                return nil
            }, onEvent: { if case .stopped(let reason) = $0 { stops.append(reason) } },
               confirm: { action, _, _ in reviewed.append(action); return false })
        }

        #expect(!(await submit("copy")))
        #expect(lookups == 0)
        #expect(reviewed == [.keyCombo("cmd+c")])
        #expect(stops == ["Approval declined."])
        settings.allowedTools = ["list_apps"]
        #expect(!(await submit("copy")))
        #expect(!(await submit("Is Finder running?")))
        #expect(lookups == 2)
        #expect(reviewed.count == 1)
        #expect(stops.suffix(2) == [AgentError.providerSetup.localizedDescription, AgentError.providerSetup.localizedDescription])
    }

    @Test func commonLaunchReplacesPreviousRepeatAndDeniedCommandsDoNot() async {
        let local = router(apps: ["Calendar"])
        _ = await local.route("scroll down")
        #expect(local.routeLaunch("open my calendar", settings: Settings()) == .openApp("Calendar"))
        var restricted = Settings()
        restricted.allowedTools = ["list_apps"]
        #expect(local.routeLaunch("open Safari", settings: restricted) == nil)
        #expect(await local.route("scroll up", settings: restricted) == nil)
        #expect(await local.route("again")?.action == .openApp("Calendar"))
    }

    @Test func repeatingASelectionNeverResolvesAnotherCopyByName() async throws {
        let local = router(apps: ["Notes"])
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".app")
        local.rememberLaunch("Notes", url: url, bundleID: "fixture.notes")
        let executor = MacExecutor()
        let (planner, _) = try await Agent.prepare(goal: "again", settings: Settings(),
            providerKey: { nil }, context: [], executor: executor, highlight: { _, _ in },
            onEvent: { _ in }, local: local)
        let action = try await planner.next()
        #expect(action == .openApp("Notes"))
        try #require(executor.selectedApplication?.url == url)
        let failed = try await executor.execute(action)
        #expect(failed.failed && failed.text.contains("Choose it again"))
        _ = try await Agent.prepare(goal: "open Safari", settings: Settings(), providerKey: { nil },
            context: [], executor: executor, highlight: { _, _ in }, onEvent: { _ in }, local: local)
        #expect(executor.selectedApplication == nil)
    }

    @Test func resetClearsBothRepeatForms() async {
        let local = router()
        _ = await local.route("scroll down")
        local.resetHistory()
        #expect(await local.route("again") == nil)
        #expect(await local.route("a little more") == nil)
    }

    @Test func localLaunchFinishesInOneStep() async {
        let recorder = Recorder()
        var settings = Settings()
        settings.maxSteps = 1
        let ok = await recorder.run(.openApp("Calendar"), settings: settings, approve: true)
        #expect(ok)
        #expect(recorder.executed == [.openApp("Calendar")])
        #expect(recorder.stopped.isEmpty)
    }

    @Test func scrollCommands() async {
        let local = router()
        #expect(await local.route("scroll down")?.action == .scroll(direction: .down, amount: 5))
        #expect(await local.route("Scroll Up.")?.action == .scroll(direction: .up, amount: 5))
        #expect(await local.route("scroll left")?.action == .scroll(direction: .left, amount: 5))
        #expect(await local.route("scroll right")?.action == .scroll(direction: .right, amount: 5))
        #expect(await local.route("scroll down a lot")?.action == .scroll(direction: .down, amount: 15))
        #expect(await local.route("scroll up far")?.action == .scroll(direction: .up, amount: 15))
        #expect(await local.route("scroll sideways") == nil)
        #expect(await local.route("scroll down slowly") == nil)
    }

    @Test func relativeRepeatsTrackTheLastRoutedCommand() async {
        let local = router()
        #expect(await local.route("again") == nil)
        #expect(await local.route("a little more") == nil)
        _ = await local.route("scroll down a lot")
        #expect(await local.route("again")?.action == .scroll(direction: .down, amount: 15))
        #expect(await local.route("a little more")?.action == .scroll(direction: .down, amount: 7))
        #expect(await local.route("repeat")?.action == .scroll(direction: .down, amount: 7))
        for expected in [3, 1, 1] {
            #expect(await local.route("a little more")?.action == .scroll(direction: .down, amount: expected))
        }
        _ = await local.route("next tab")
        #expect(await local.route("again")?.action == .keyCombo("ctrl+tab"))
        #expect(await local.route("a little more") == nil)
        _ = await local.route("open the settings menu") // a miss leaves the state alone
        #expect(await local.route("again")?.action == .keyCombo("ctrl+tab"))
    }

    @Test func navigationAndEditorChords() async {
        let expected = [
            "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "new tab": "cmd+t", "reopen tab": "cmd+shift+t",
            "reload": "cmd+r", "refresh": "cmd+r", "go back": "cmd+[", "go forward": "cmd+]", "zoom in": "cmd+=",
            "zoom out": "cmd+-", "reset zoom": "cmd+0", "top of page": "cmd+up", "bottom of page": "cmd+down",
            "copy": "cmd+c", "paste": "cmd+v", "cut": "cmd+x", "undo": "cmd+z", "redo": "cmd+shift+z",
            "select all": "cmd+a", "save": "cmd+s", "minimize": "cmd+m", "hide": "cmd+h"
        ]
        let local = router()
        for (phrase, keys) in expected {
            #expect(await local.route(phrase)?.action == .keyCombo(keys))
            // Every chord must be one the executor can actually post.
            #expect(keys.split(separator: "+").last.map { Input.codes[String($0)] != nil } == true)
        }
        #expect(await local.route("copy that") == nil)
    }

    @Test func blockedLaunchDoesNotScanAppsOrReplaceHistory() async {
        var lookups = [String]()
        let local = LocalCommandRouter(resolveApp: { lookups.append($0); return "Sample" })
        #expect(await local.route("open Sample")?.action == .openApp("Sample"))
        var settings = Settings()
        settings.allowedTools = ["wait"]
        #expect(await local.route("open Another", settings: settings) == nil)
        #expect(await local.route("again", settings: settings) == nil)
        #expect(lookups == ["sample"])
        #expect(await local.route("again")?.action == .openApp("Sample"))
        #expect(lookups == ["sample", "sample"])
    }

    @Test func directLaunchOnlyForKnownApps() async {
        let local = router()
        #expect(await local.route("open safari")?.action == .openApp("Safari"))
        #expect(await local.route("Launch Notes!")?.action == .openApp("Notes"))
        #expect(await local.route("switch to safari")?.action == .openApp("Safari"))
        #expect(await local.route("open the settings menu") == nil)
        #expect(await local.route("open") == nil)
        #expect(await local.route("open ../Safari") == nil)
    }

    @Test func pressResolvesUniqueLabelsOnly() async throws {
        let window = snapshot([
            UIAttributes(role: "AXButton", title: "Save…"),
            UIAttributes(role: "AXStaticText", value: "Cancel"),
            UIAttributes(role: "AXStaticText", title: "Export"),
            UIAttributes(role: "AXButton", title: "OK"),
            UIAttributes(role: "AXLink", title: "ok")
        ])
        let local = router(window: window)
        let route = try #require(await local.route("click save"))
        #expect(route.action == .press("e2"))
        #expect(route.window?.tree.descriptions["e2"]?.title == "Save…")
        #expect(await local.route("press SAVE")?.action == .press("e2"))
        #expect(await local.route("click ok") == nil, "ambiguous")
        #expect(await local.route("click export") == nil, "not pressable")
        #expect(await local.route("click cancel") == nil, "not found")
        #expect(await router(window: nil).route("click save") == nil, "no window")
    }

    @Test func politenessIsStripped() async {
        let local = router()
        #expect(await local.route("please scroll down")?.action == .scroll(direction: .down, amount: 5))
        #expect(await local.route("can you zoom in please")?.action == .keyCombo("cmd+="))
        #expect(await local.route("Could you please go back?")?.action == .keyCombo("cmd+["))
        #expect(await local.route("would you  undo, please.")?.action == .keyCombo("cmd+z"))
        // Voice dictation and macOS text replacement end sentences with a typographic
        // ellipsis. Treating it as a label character silently disabled every local shortcut.
        #expect(await local.route("Scroll down\u{2026}")?.action == .scroll(direction: .down, amount: 5))
        #expect(await local.route("open Safari\u{2026}")?.action == .openApp("Safari"))
    }

    @Test func negationsAndCompoundsAreRejected() async {
        let local = router(window: snapshot([UIAttributes(role: "AXButton", title: "Save")]))
        for phrase in ["don't scroll down", "Don’t scroll down", "do not close", "never paste", "stop scrolling",
                       "no scroll down", "please don't copy", "scroll down and then click save", "copy and paste",
                       "scroll down then up", "copy, paste", "undo; redo", "click save and close"] {
            #expect(await local.route(phrase) == nil, "\(phrase)")
        }
        #expect(local.last == nil)
    }

    // MARK: Policy still applies to routed actions

    @Test func scrollRunsWithoutApproval() async {
        let recorder = Recorder()
        #expect(await recorder.run(.scroll(direction: .down, amount: 5)))
        #expect(recorder.executed == [.scroll(direction: .down, amount: 5)])
        #expect(recorder.prompts.isEmpty)
        #expect(Settings().permits("scroll"))
    }

    @Test func pressAndShortcutsStillNeedApproval() async {
        for action: Action in [.press("e2"), .keyCombo("ctrl+tab"), .keyCombo("cmd+s")] {
            let recorder = Recorder()
            recorder.target = "Safari (1) AXButton Delete"
            #expect(!(await recorder.run(action)))
            #expect(recorder.prompts.count == 1)
            #expect(recorder.executed.isEmpty)
            #expect(recorder.stopped == "Approval declined.")
        }
        let approved = Recorder()
        #expect(await approved.run(.press("e2"), approve: true))
        #expect(approved.executed == [.press("e2")])
        #expect(approved.prompts == ["Allow changes in Safari (1)?"])
    }

    @Test func disallowedRoutedActionsAreBlocked() async {
        var settings = Settings()
        settings.allowedTools = ["list_apps"]
        for action: Action in [.scroll(direction: .up, amount: 5), .openApp("Safari")] {
            let recorder = Recorder()
            #expect(!(await recorder.run(action, settings: settings, approve: true)))
            #expect(recorder.executed.isEmpty)
            #expect(recorder.prompts.isEmpty)
        }
    }

    @Test func scrollTargetsIncludeUnnamedPanesAndUseOnlyTheNearestAncestor() {
        let rows = [UIAttributes(role: "AXWindow"), UIAttributes(role: "AXScrollArea"),
                    UIAttributes(role: "AXScrollArea"), UIAttributes(role: "AXRow")]
        let tree = UITree(root: 0, attributes: { rows[$0] }, children: { $0 == 3 ? [] : [$0 + 1] })
        #expect(tree.elements["e2"] == 1 && tree.elements["e3"] == 2)
        let hit = MacExecutor.nearestScrollArea(from: 3, role: { rows[$0].role }, parent: { $0 - 1 })
        #expect(hit == 2)
        let missing = MacExecutor.nearestScrollArea(from: 3, role: { _ in nil }, parent: { _ in 2 })
        #expect(missing == nil)
        let cycle = MacExecutor.nearestScrollArea(from: 3, role: { rows[$0].role }, parent: { $0 })
        #expect(cycle == nil)
    }

    @Test func hoverAndPaneIdentityUseTheContainingWindow() {
        let roles = ["AXWindow", "AXScrollArea", "AXButton", "AXHelpTag", "AXScrollArea", "AXWindow"]
        let parents = [nil, 0, 1, 2, 1, nil]
        let hits = PointerTargets<Int>(role: { roles[$0] }, parent: { parents[$0] },
            window: { $0 == 5 ? 5 : nil }, same: { $0 == $1 })
        #expect(hits.belongs(1, to: 0))
        #expect(hits.region(3, in: 0) == 1)
        let original = hits.region(2, in: 0)
        #expect(original == 1)
        #expect(hits.matches(3, region: 1, in: 0))
        #expect(!hits.matches(4, region: 1, in: 0))
        #expect(!hits.matches(5, region: 1, in: 0))
        #expect(!hits.belongs(5, to: 0))
        let cycle = PointerTargets<Int>(role: { _ in "AXRow" }, parent: { $0 }, window: { _ in nil }, same: { $0 == $1 })
        #expect(!cycle.belongs(1, to: 0))
    }

    @Test func clippedPaneAvoidsNestedCenterAndRefusesCoveredTargets() throws {
        let visible = CGRect(x: 200, y: 0, width: 120, height: 200)
        let pane = CGRect(x: 250, y: 40, width: 190, height: 200)
        let geometry = try #require(ScrollGeometry(visible: visible, pane: { pane }))
        let bounds = CGRect(x: 250, y: 40, width: 70, height: 160)
        #expect(geometry.bounds == bounds)
        let nested = CGRect(x: 270, y: 80, width: 30, height: 80)
        for start in [CGPoint.zero, CGPoint(x: 285, y: 120)] {
            let point = try #require(geometry.destination(from: start) { bounds.contains($0) && !nested.contains($0) })
            #expect(bounds.contains(point) && !nested.contains(point))
        }
        #expect(geometry.destination(from: .zero) { _ in false } == nil)
        #expect(ScrollGeometry(visible: visible, pane: { nil }) == nil)
        #expect(ScrollGeometry(visible: visible, pane: { CGRect(x: 0, y: 0, width: 50, height: 50) }) == nil)
    }

    @Test func scrollRequiresVerifiedWindowUnderPointer() async throws {
        var bounds: CGRect?
        var pointer = CGPoint(x: 120, y: 120)
        var matches = true
        var posted = 0
        func attempt() async throws -> Bool {
            try await MacExecutor.scrollIfTargeted(frame: { bounds }, pointer: { pointer },
                move: { pointer = $0 }, matches: { _ in matches }, post: { posted += 1; return true })
        }
        let unreadable = try await attempt()
        #expect(!unreadable)
        #expect(pointer.x == 120)
        bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        matches = false
        let covered = try await attempt()
        #expect(!covered)
        #expect(pointer.x == 50)
        #expect(posted == 0)
        matches = true
        let verified = try await attempt()
        #expect(verified)
        #expect(posted == 1)
    }

    @Test func failedActionStopsRun() async {
        let recorder = Recorder()
        recorder.result = ActionResult("Scroll failed.", failed: true)
        let ok = await recorder.run(.scroll(direction: .down, amount: 5))
        #expect(!ok)
        #expect(recorder.stopped == "Scroll failed.")
        #expect(recorder.executed.count == 1)
    }

    @Test func resolutionUsesRunDeadline() async {
        let recorder = Recorder()
        var settings = Settings()
        settings.timeoutSeconds = 1
        let local = LocalCommandRouter(resolveApp: { _ in nil }, frontWindow: {
            try? await Task.sleep(for: .seconds(5))
            return nil
        })
        let ok = await AgentLoop.run(prepare: {
            _ = await local.route("click Save")
            return (LocalFastPathPlanner(.listApps), recorder)
        }, settings: settings, onEvent: {
            if case .stopped(let reason) = $0 { recorder.stopped = reason }
        }, confirm: { _, _, _ in true })
        #expect(!ok)
        #expect(recorder.stopped == "Timed out.")
        #expect(recorder.executed.isEmpty)
    }
}
