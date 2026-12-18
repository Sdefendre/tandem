import Foundation
import Testing
@testable import TandemCore

@MainActor
final class Fixture: Planner, Executor {
    var script: [Action]
    var actions = [Action]()
    var calls = [Action]()
    var results = [ActionResult]()
    var statuses = [ToolStatus]()
    var cancelAfterExecution = false
    var reason = ""
    var target = "Delete"
    var settings = Settings()
    var failExecution = false
    var expectsExecution = false
    var acceptsEarlyDone = false

    init(_ script: [Action]) { self.script = script }
    func next() async throws -> Action {
        guard !script.isEmpty else { throw AgentError.invalidResponse }
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) { results.append(result) }
    func context(for action: Action) -> String { target }
    var requiresObservedAction: Bool { expectsExecution }
    func allowsCompletionWithoutAction(_ summary: String) -> Bool { acceptsEarlyDone }
    func execute(_ action: Action) async throws -> ActionResult {
        actions.append(action)
        if case .wait(let ms) = action { try await Task.sleep(for: .milliseconds(ms)) }
        if cancelAfterExecution { withUnsafeCurrentTask { $0?.cancel() } }
        return ActionResult("ok", failed: failExecution)
    }

    func run(planner: Planner? = nil, approval: @escaping Approval = { _, _, _ in false }) async -> Bool {
        await AgentLoop.run(planner: planner ?? self, executor: self, settings: settings, onEvent: { event in
            if case .call(let action) = event { self.calls.append(action) }
            if case .result(_, let status, _) = event { self.statuses.append(status) }
            if case .stopped(let message) = event { self.reason = message }
        }, confirm: approval)
    }
}

struct LoopTests {
    @Test @MainActor func testUnadvertisedActionCannotExecute() async {
        let fixture = Fixture([.runAppleScript("return 1")])
        fixture.settings.allowedTools = ["list_apps"]
        _ = await fixture.run { _, _, _ in true }
        #expect(fixture.actions.isEmpty)
        #expect(fixture.calls.count == 1)
    }

    @Test @MainActor func testMaxSteps() async {
        let fixture = Fixture([.listApps, .getUITree, .done("ok")])
        fixture.settings.maxSteps = 1
        let finished = await fixture.run()
        #expect(!finished)
        #expect(fixture.actions == [.listApps])
        #expect(fixture.results.count == 1)
        #expect(fixture.reason == "Step limit reached.")
    }

    @Test @MainActor func testStop() async {
        let fixture = Fixture([.wait(milliseconds: 5000), .listApps])
        let task = Task { await fixture.run() }
        while fixture.actions.isEmpty { await Task.yield() }
        task.cancel()
        let finished = await task.value
        #expect(!finished)
        #expect(fixture.calls == [.wait(milliseconds: 5000)])
        #expect(fixture.reason == "Cancelled.")
        #expect(fixture.statuses == [.interrupted])
    }

    @Test @MainActor func testCompletedResultIsVisibleWhenCancelledBeforeObservation() async {
        let fixture = Fixture([.openApp("Finder"), .listApps])
        fixture.cancelAfterExecution = true
        _ = await fixture.run()
        #expect(fixture.calls == [.openApp("Finder")])
        #expect(fixture.statuses == [.ok])
        #expect(fixture.results.isEmpty)
        #expect(fixture.reason == "Cancelled.")
    }

    @Test @MainActor func testConfirmationGateAndTrail() async {
        let fixture = Fixture([.press("e1"), .keyCombo("cmd+delete"), .done("ok")])
        var count = 0
        let finished = await fixture.run { _, _, _ in
            count += 1
            return count == 1
        }
        #expect(count == 2)
        #expect(!finished)
        #expect(fixture.actions == [.press("e1")])
        #expect(fixture.calls == [.press("e1"), .keyCombo("cmd+delete")])
        #expect(fixture.reason == "Approval declined.")
    }

    @Test @MainActor func testIndependentActionsSurviveTerminalFocus() async {
        let fixture = Fixture([.openURL("https://example.org/"), .runAppleScript("return 1"), .done("ok")])
        let finished = await fixture.run { _, _, _ in
            fixture.target += " changed"
            return true
        }
        #expect(finished)
        #expect(fixture.actions == [.openURL("https://example.org/"), .runAppleScript("return 1")])
    }

    @Test @MainActor func testReadAndTypingRequireConsent() async {
        for action: Action in [.getUITree, .typeText(" ")] {
            let fixture = Fixture([action])
            fixture.target = "TextEdit (22)"
            _ = await fixture.run()
            #expect(fixture.actions.isEmpty)
            #expect(fixture.reason == "Approval declined.")
        }
    }

    @Test @MainActor func testChangedTargetStopsAfterApproval() async {
        let fixture = Fixture([.press("e1")])
        _ = await fixture.run { _, _, _ in fixture.target = "Other"; return true }
        #expect(fixture.actions.isEmpty)
        #expect(fixture.reason == "Target changed during approval.")
    }

    @Test @MainActor func testTimeout() async {
        let fixture = Fixture([.wait(milliseconds: 5000), .done("late")])
        fixture.settings.timeoutSeconds = 1
        _ = await fixture.run()
        #expect(fixture.reason == "Timed out.")
        #expect(fixture.statuses == [.interrupted])
        #expect(fixture.calls.count == 1)
    }

    @Test @MainActor func testDoneAndDisabledVision() async {
        let fixture = Fixture([.done("ok")])
        let finished = await fixture.run()
        #expect(finished)
        #expect(fixture.calls == [.done("ok")])
        #expect(fixture.actions.isEmpty)
        let blind = Fixture([.screenshot])
        _ = await blind.run { _, _, _ in true }
        #expect(blind.actions.isEmpty)
    }

    @Test @MainActor func testExecutionRequestCannotClaimSuccessWithoutAction() async {
        let fixture = Fixture([.getUITree, .done("Completed")])
        fixture.expectsExecution = true
        let finished = await fixture.run { _, _, _ in true }
        #expect(!finished)
        #expect(fixture.actions == [.getUITree])
        #expect(fixture.reason == "The requested desktop action was not attempted.")
    }

    @Test @MainActor func failedChangeCannotBeReportedAsSuccess() async {
        let fixture = Fixture([.openApp("Calendar"), .done("Opened Calendar")])
        fixture.expectsExecution = true
        fixture.failExecution = true
        #expect(!(await fixture.run()))
        #expect(fixture.statuses == [.failed])
        #expect(fixture.reason.contains("last desktop action failed"))
    }

    @Test @MainActor func testExecutionRequestRetainsClarificationAndBlockerReplies() async {
        for summary in ["Which account should I use?", "Blocked by missing permission."] {
            let fixture = Fixture([.done(summary)])
            fixture.expectsExecution = true
            fixture.acceptsEarlyDone = summary.contains("?") || summary.lowercased().contains("blocked")
            #expect(await fixture.run())
        }
    }

    @Test @MainActor func testRepeatedCreateNoteIsReportedWithoutSecondSideEffect() async {
        let fixture = Fixture([.createNote("draft"), .createNote("draft"), .done("Created")])
        #expect(await fixture.run())
        #expect(fixture.actions == [.createNote("draft")])
        #expect(fixture.results.count == 2)
        #expect(fixture.results.last?.text.contains("already created") == true)
    }
}
