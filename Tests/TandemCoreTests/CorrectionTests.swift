import Foundation
import Testing
@testable import TandemCore

/// Records the order of planner calls and corrections, and lets a test speak while an action runs.
@MainActor
private final class CorrectableRun: Planner, Executor {
    var script: [Action]
    var log = [String]()
    var events = [String]()
    var revises = true
    var executionRequests = 0
    var failNextAfterCorrection = false
    var requiresObservedAction: Bool { executionRequests > 0 }
    func allowsCompletionWithoutAction(_ summary: String) -> Bool { !requiresObservedAction }
    var duringExecution: (Action) -> Void = { _ in }

    init(_ script: [Action]) { self.script = script }

    func next() async throws -> Action {
        log.append("next")
        if failNextAfterCorrection, log.contains(where: { $0.hasPrefix("correct") }) { throw AgentError.network }
        guard !script.isEmpty else { throw AgentError.invalidResponse }
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) { log.append("observe") }
    func correct(_ text: String) -> Bool {
        guard revises else { return false }
        log.append("correct: " + text)
        if text.hasPrefix("create") { executionRequests += 1 }
        return true
    }
    func context(for action: Action) -> String { "Fixture" }
    var executionError: Error?
    func execute(_ action: Action) async throws -> ActionResult {
        duringExecution(action)
        if let executionError { throw executionError }
        if case .wait(let ms) = action { try await Task.sleep(for: .milliseconds(ms)) }
        return ActionResult("ok")
    }

    func run(_ corrections: Corrections) async -> Bool {
        await AgentLoop.run(planner: self, executor: self, settings: Settings(), corrections: corrections,
                            onEvent: { event in
                                switch event {
                                case .corrected(let text): self.events.append("corrected: " + text)
                                case .stopped(let reason): self.events.append("stopped: " + reason)
                                case .finished: self.events.append("finished")
                                case .result(let name, let status): self.events.append("\(name): \(status)")
                                default: break
                                }
                            }, confirm: { _, _ in false })
    }
}

@MainActor
struct CorrectionTests {
    @Test func correctionsJoinTheRunAtTheNextBoundaryInOrder() async {
        let run = CorrectableRun([.listApps, .wait(milliseconds: 1), .done("ok")])
        let corrections = Corrections()
        run.duringExecution = { action in
            if action == .listApps {
                corrections.add("  use Safari instead ")
                corrections.add("and keep the tab")
                #expect(corrections.pending == ["use Safari instead", "and keep the tab"])
            }
        }
        let finished = await run.run(corrections)
        #expect(finished)
        #expect(run.log == ["next", "observe", "correct: use Safari instead", "correct: and keep the tab",
                            "next", "observe", "next"])
        #expect(run.events.filter { !$0.contains(": ok") }
            == ["corrected: use Safari instead", "corrected: and keep the tab", "finished"])
        #expect(corrections.pending.isEmpty)
    }

    @Test func plannerThatCannotReviseLeavesCorrectionsForTheCaller() async {
        let run = CorrectableRun([.listApps, .done("ok")])
        run.revises = false
        let corrections = Corrections()
        run.duringExecution = { _ in corrections.add("open Notes") }
        #expect(await run.run(corrections))
        #expect(run.events.filter { !$0.contains(": ok") } == ["finished"])
        #expect(corrections.drain() == ["open Notes"])
        #expect(corrections.pending.isEmpty)
    }

    @Test func cancellationLeavesQueuedCorrectionsUnapplied() async {
        let run = CorrectableRun([.wait(milliseconds: 5000), .listApps])
        let corrections = Corrections()
        let task = Task { await run.run(corrections) }
        run.duringExecution = { _ in corrections.add("never mind the tab") }
        while corrections.pending.isEmpty { await Task.yield() }
        task.cancel()
        #expect(await task.value == false)
        #expect(run.events.last == "stopped: Cancelled.")
        #expect(!run.events.contains { $0.hasPrefix("corrected") })
        #expect(!run.log.contains { $0.hasPrefix("correct") })
        #expect(corrections.pending == ["never mind the tab"])
    }

    @Test func blankCorrectionsAreIgnored() {
        let corrections = Corrections()
        for text in ["", "   ", "...", "\n"] { corrections.add(text) }
        #expect(corrections.pending.isEmpty)
    }

    @Test func chatPlannerSendsTheCorrectionAfterTheToolResult() throws {
        let planner = try ChatPlanner(goal: "Open the report", settings: Settings(), apiKey: "")
        let call = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"c1","type":"function","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#
        _ = try planner.consume(Data(call.utf8))
        planner.observe(ActionResult("Finder"))
        #expect(planner.correct("use the March report"))
        let messages = try #require(try planner.requestBody(liveImage: nil)["messages"] as? [[String: Any]])
        #expect(messages.suffix(2).map { $0["role"] as? String } == ["tool", "user"])
        #expect(messages.last?["content"] as? String == "User correction while running: use the March report")
    }

    @Test func failedPlannerRequestKeepsTheCorrectionForTheCaller() async {
        let run = CorrectableRun([.listApps, .done("ok")])
        run.failNextAfterCorrection = true
        let corrections = Corrections()
        run.duringExecution = { _ in corrections.add("use Safari instead") }
        #expect(await run.run(corrections) == false)
        #expect(run.log.contains("correct: use Safari instead"))
        #expect(!run.events.contains { $0.hasPrefix("corrected") }, "Applied only after its request succeeds")
        #expect(corrections.pending.isEmpty)
        #expect(corrections.drain() == ["use Safari instead"])
    }

    @Test func correctionAskingForAnActionNeedsASuccessfulActionAfterIt() async {
        let run = CorrectableRun([.openFolder("Downloads"), .done("Done.")])
        run.executionRequests = 1
        let corrections = Corrections()
        run.duringExecution = { _ in corrections.add("create a note instead") }
        #expect(await run.run(corrections) == false)
        #expect(run.events.contains("corrected: create a note instead"))
        #expect(run.events.last == "stopped: The requested desktop action was not attempted.")
    }

    @Test func pointerTakeoverStopsAsInterruptedWithTheTakeoverReason() async {
        let run = CorrectableRun([.openFolder("Downloads")])
        run.executionError = AgentError.takeover
        let corrections = Corrections()
        run.duringExecution = { _ in corrections.add("use Desktop") }
        #expect(await run.run(corrections) == false)
        #expect(run.events == ["open_folder: interrupted", "stopped: " + AgentEvent.takeoverReason])
    }

    @Test func aQueuedCorrectionCanBeDiscardedBeforeItIsApplied() {
        let corrections = Corrections()
        corrections.add("first")
        corrections.add("second")
        corrections.discard(at: 0, "second")
        #expect(corrections.pending == ["first", "second"], "A stale row never removes another correction")
        corrections.discard(at: 1, "second")
        #expect(corrections.pending == ["first"])
    }

    @Test func chatPlannerReArmsTheExecutionRequirementForAnActionCorrection() throws {
        let planner = try ChatPlanner(goal: "What is in this folder?", settings: Settings(), apiKey: "")
        #expect(!planner.requiresObservedAction)
        _ = planner.correct("actually just keep it open")
        #expect(planner.executionRequests == 0)
        _ = planner.correct("Create a note with the file names")
        #expect(planner.requiresObservedAction && planner.executionRequests == 1)
        #expect(!planner.allowsCompletionWithoutAction("Here are the files."))
    }

    @Test func correctionSpeechNeverFallsBackToServerRecognition() throws {
        #expect(try AppleSpeechTranscriber.onDevice(supported: true, required: true))
        #expect(try AppleSpeechTranscriber.onDevice(supported: false, required: false) == false)
        #expect(throws: SpeechError.onDeviceUnavailable) {
            try AppleSpeechTranscriber.onDevice(supported: false, required: true)
        }
    }
}
