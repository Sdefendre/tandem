import Foundation
import Testing
@testable import TandemCore

@MainActor
final class Fixture: Planner, Executor {
    var script: [Action]
    var actions = [Action]()
    var calls = [Action]()
    var results = [ActionResult]()
    var responses = [ActionResult]()
    var changes = [String]()
    var completion: String?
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
        if !responses.isEmpty { return responses.removeFirst() }
        return ActionResult("ok", failed: failExecution)
    }

    func run(planner: Planner? = nil, approval: @escaping Approval = { _, _, _ in false }) async -> Bool {
        await AgentLoop.run(planner: planner ?? self, executor: self, settings: settings, onEvent: { event in
            if case .call(let action) = event { self.calls.append(action) }
            if case .result(_, let status, let change) = event {
                self.statuses.append(status)
                if let change { self.changes.append(change.summary) }
            }
            if case .finished(let message) = event { self.completion = message }
            if case .stopped(let message) = event { self.reason = message }
        }, confirm: approval)
    }
}

struct LoopTests {
    private let unverified = "Finished — no observed change: no desktop action produced a verified UI change."

    private func titleChange(_ title: String, partial: Bool = false) -> ChangeReport {
        func window(_ name: String) -> WindowState {
            WindowState(app: 1, window: WindowID(tag: 1), nodes: [UIAttributes(role: "AXWindow", title: name)],
                        incomplete: partial)
        }
        return UIDiff.report(window("Draft"), window(title))
    }

    @Test @MainActor func completionCitesOnlyTheLastVerifiedChange() async {
        let fixture = Fixture([.press("e1"), .press("e2"), .getUITree, .done("Saved")])
        let latest = titleChange("Saved", partial: true)
        fixture.responses = [ActionResult("ok", change: titleChange("Edited")), ActionResult("ok", change: latest)]
        #expect(await fixture.run { _, _, _ in true })
        #expect(fixture.completion == "Saved\nFinished — last verified change: \(latest.summary)")
    }

    @Test @MainActor func completionFlagsUnchangedInconclusiveAndMissingComparisons() async {
        for report in [UIDiff.plain(UIDiff.unchanged), UIDiff.plain(UIDiff.partialUnchanged), UIDiff.report(nil, nil), nil] {
            let fixture = Fixture([.press("e1"), .done("Done")])
            fixture.expectsExecution = true
            fixture.responses = [ActionResult("ok", change: report)]
            #expect(await fixture.run { _, _, _ in true })
            #expect(fixture.completion == "Done\n\(unverified)")
        }
    }

    @Test @MainActor func completionDistinguishesEarlierChangeFromFinalChange() async {
        let changed = ActionResult("ok", change: titleChange("Edited"))
        let unchanged = ActionResult("ok", change: UIDiff.plain(UIDiff.unchanged))
        for changedLast in [true, false] {
            let fixture = Fixture([.press("e1"), .press("e2"), .listApps, .done("Done")])
            fixture.responses = changedLast ? [unchanged, changed] : [changed, unchanged]
            #expect(await fixture.run { _, _, _ in true })
            let warning = changedLast ? "" : "\nFinal desktop action: no observed change."
            #expect(fixture.completion == "Done\nFinished — last verified change: 1 change: window title 'Draft' -> 'Edited'" + warning)
        }
    }

    @Test @MainActor func failedStepCannotSupplyEvidenceEvenWhenDoneIsAllowed() async {
        let fixture = Fixture([.press("e1"), .done("Blocked")])
        fixture.expectsExecution = true
        fixture.acceptsEarlyDone = true
        fixture.responses = [ActionResult("failed", failed: true, change: titleChange("Edited"))]
        #expect(await fixture.run { _, _, _ in true })
        #expect(fixture.completion == "Blocked\n\(unverified)")
    }

    @Test @MainActor func completionRespectsRedactionAndWithholding() async {
        let change = titleChange("sk-" + String(repeating: "x", count: 25))
        for action in [Action.press("e1"), .keyCombo("tab")] {
            let fixture = Fixture([action, .done("Done")])
            fixture.responses = [ActionResult("ok", change: change)]
            #expect(await fixture.run { _, _, _ in true })
            let expected = action == .press("e1") ? "1 change: window title 'Draft' -> '[REDACTED_API_KEY]'"
                : "1 change (1 title); text withheld pending approval"
            #expect(fixture.changes == [expected])
            #expect(fixture.completion == "Done\nFinished — last verified change: \(expected)")
        }
    }

    @Test @MainActor func readOnlyAndGuideCompletionsStayUnchanged() async {
        let fixture = Fixture([.listApps, .getUITree, .highlight("e1"), .annotate([.circle(id: "e1")]),
                               .clearAnnotations, .screenshot, .wait(milliseconds: 0), .done("Look here.")])
        fixture.settings.allowedTools = Settings.readOnlyTools
        fixture.settings.vision = true
        #expect(await fixture.run { _, _, _ in true })
        #expect(fixture.completion == "Look here.")
    }

    @Test @MainActor func localLaunchAlsoReportsMissingUIEvidence() async {
        let fixture = Fixture([])
        #expect(await fixture.run(planner: LocalFastPathPlanner(.openApp("Notes"))))
        #expect(fixture.completion == "Opened Notes.\n\(unverified)")
    }

    @Test @MainActor func launchRequiresAConfirmedSwitchToReportChange() async {
        for prior: pid_t? in [21, 42, nil] {
            let fixture = Fixture([])
            fixture.responses = [ActionResult(frontmostApp: "Private display name", pid: 42, previousPID: prior)]
            #expect(await fixture.run(planner: LocalFastPathPlanner(.openApp("Notes"))))
            let evidence = prior == 21 ? "Finished — last verified change: the requested app came to the front." : unverified
            #expect(fixture.completion == "Opened Notes.\n\(evidence)")
        }
    }

    @Test @MainActor func launchEvidenceDoesNotVerifyALaterAction() async {
        let fixture = Fixture([.openApp("Notes"), .keyCombo("tab"), .done("Done")])
        fixture.responses = [ActionResult(frontmostApp: "Notes", pid: 42, previousPID: 21)]
        #expect(await fixture.run())
        #expect(fixture.results.first?.text == "Verified frontmost: Notes")
        #expect(fixture.completion == "Done\nFinished — last verified change: the requested app came to the front."
                + "\nFinal desktop action: no observed change.")
    }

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

    @Test func testTimeout() async {
        // AgentLoop sets its deadline before queuing work on the main actor.
        // Give it a main actor other tests can't block before the first call.
        await #expect(processExitsWith: .success) { @MainActor in
            let wait = Action.wait(milliseconds: 5000)
            let fixture = Fixture([wait, .done("late")])
            fixture.settings.timeoutSeconds = 1
            let finished = await fixture.run()
            try #require(!finished)
            try #require(fixture.reason == "Timed out.")
            try #require(fixture.calls == [wait])
            try #require(fixture.actions == [wait])
            try #require(fixture.statuses == [.interrupted])
        }
    }

    @Test @MainActor func testDoneAndDisabledVision() async {
        let fixture = Fixture([.done("ok")])
        let finished = await fixture.run()
        #expect(finished)
        #expect(fixture.calls == [.done("ok")])
        #expect(fixture.completion == "ok")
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
        #expect(fixture.completion == nil)
    }

    @Test @MainActor func failedChangeCannotBeReportedAsSuccess() async {
        let fixture = Fixture([.openApp("Calendar"), .done("Opened Calendar")])
        fixture.expectsExecution = true
        fixture.failExecution = true
        #expect(!(await fixture.run()))
        #expect(fixture.statuses == [.failed])
        #expect(fixture.reason == "The last desktop action failed. Check the target before retrying.")
        #expect(fixture.completion == nil)
    }

    @Test @MainActor func testExecutionRequestRetainsClarificationAndBlockerReplies() async {
        for summary in ["Which account should I use?", "Blocked by missing permission."] {
            let fixture = Fixture([.done(summary)])
            fixture.expectsExecution = true
            fixture.acceptsEarlyDone = summary.contains("?") || summary.lowercased().contains("blocked")
            #expect(await fixture.run())
            #expect(fixture.completion == summary)
        }
    }

    @Test @MainActor func testRepeatedCreateNoteIsReportedWithoutSecondSideEffect() async {
        let fixture = Fixture([.createNote("draft"), .createNote("draft"), .done("Created")])
        #expect(await fixture.run())
        #expect(fixture.actions == [.createNote("draft")])
        #expect(fixture.results.count == 2)
        #expect(fixture.results.last?.text.contains("already created") == true)
        #expect(fixture.completion == "Created\n\(unverified)")
    }
}
