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
    var duringExecution: (Action) -> Void = { _ in }

    init(_ script: [Action]) { self.script = script }

    func next() async throws -> Action {
        log.append("next")
        guard !script.isEmpty else { throw AgentError.invalidResponse }
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) { log.append("observe") }
    func correct(_ text: String) -> Bool {
        guard revises else { return false }
        log.append("correct: " + text)
        return true
    }
    func context(for action: Action) -> String { "Fixture" }
    func execute(_ action: Action) async throws -> ActionResult {
        duringExecution(action)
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
        #expect(run.events == ["corrected: use Safari instead", "corrected: and keep the tab", "finished"])
        #expect(corrections.pending.isEmpty)
    }

    @Test func plannerThatCannotReviseLeavesCorrectionsForTheCaller() async {
        let run = CorrectableRun([.listApps, .done("ok")])
        run.revises = false
        let corrections = Corrections()
        run.duringExecution = { _ in corrections.add("open Notes") }
        #expect(await run.run(corrections))
        #expect(run.events == ["finished"])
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
        #expect(run.events == ["stopped: Cancelled."])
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
}
