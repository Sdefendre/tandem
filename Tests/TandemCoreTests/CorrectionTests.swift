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
                                case .result(let name, let status, _): self.events.append("\(name): \(status)")
                                case .tookOver: self.events.append("tookOver")
                                default: break
                                }
                            }, confirm: { _, _, _ in false })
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
        #expect(run.events == ["open_folder: interrupted", "tookOver", "stopped: " + AgentEvent.takeoverReason])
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

    @Test func staleDiscardAndSendingCannotLoseIdenticalDrafts() throws {
        let queue = Corrections()
        queue.add("same words")
        let discarded = try #require(queue.queued.first)
        queue.discard(id: discarded.id)
        queue.savePartial("same words")
        queue.add("same words")
        queue.discard(id: discarded.id)
        let next = try #require(queue.queued.first)
        let run = CorrectableRun([])
        queue.fold(into: run)
        queue.discard(id: next.id)
        #expect(queue.sending == ["same words"])
        #expect(run.log == ["correct: same words"])
        queue.applied(onEvent: { _ in })
        queue.add("after")
        #expect(queue.drain() == ["same words", "after"])
        #expect(queue.drain().isEmpty)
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

    @Test func scrollingRequiresExecutionOnlyWhenAvailable() throws {
        var settings = Settings()
        settings.allowedTools = ["scroll"]
        let planner = try ChatPlanner(goal: "Please scroll down to the comments", settings: settings, apiKey: "")
        #expect(planner.requiresObservedAction)
        #expect(!planner.allowsCompletionWithoutAction("Scrolled."))
        _ = planner.correct("Actually, scroll up")
        #expect(planner.executionRequests == 2)
        settings.allowedTools = ["get_ui_tree"]
        let guide = try ChatPlanner(goal: "Scroll to the top", settings: settings, apiKey: "")
        #expect(!guide.requiresObservedAction)
    }

    @Test func correctionSpeechNeverFallsBackToServerRecognition() throws {
        #expect(try AppleSpeechTranscriber.onDevice(supported: true, required: true))
        #expect(try AppleSpeechTranscriber.onDevice(supported: false, required: false) == false)
        #expect(throws: SpeechError.onDeviceUnavailable) {
            try AppleSpeechTranscriber.onDevice(supported: false, required: true)
        }
    }

    @Test func spokenOpenersDoNotHideAnActionCorrection() {
        for text in ["Actually, create a note instead", "No, open Desktop instead", "Wait, click Cancel",
                     "Instead, save it to Documents", "Also open Safari", "Okay... no. Sorry, just open Notes",
                     "and then type hello"] {
            #expect(ChatPlanner.intent(of: text) == .act, "\(text)")
        }
        for text in ["actually just keep it open", "No, the March one", "Wait.", "Also the second tab", ""] {
            #expect(ChatPlanner.intent(of: text) == .other, "\(text)")
        }
        for text in ["Don't create anything, just explain how", "Actually, do not open it", "No need to save it",
                     "Stop, never mind", "Okay, forget the note"] {
            #expect(ChatPlanner.intent(of: text) == .withdraw, "\(text)")
        }
    }

    @Test func chatPlannerSeesAPrefixedActionCorrection() throws {
        let planner = try ChatPlanner(goal: "What is in this folder?", settings: Settings(), apiKey: "")
        _ = planner.correct("Actually, create a note instead")
        #expect(planner.requiresObservedAction && planner.executionRequests == 1)
    }

    @Test func aWithdrawnActionNoLongerNeedsToRun() throws {
        let planner = try ChatPlanner(goal: "Create a note with today's tasks", settings: Settings(), apiKey: "")
        #expect(planner.requiresObservedAction)
        _ = planner.correct("Don't create anything, just explain how")
        #expect(!planner.requiresObservedAction)
        #expect(planner.allowsCompletionWithoutAction("Open Notes and choose File > New Note."))
        _ = planner.correct("Actually, create it after all")
        #expect(planner.requiresObservedAction)
    }

    private func roles(_ planner: ChatPlanner, liveImage: Data? = nil) throws -> [[String: Any]] {
        let messages = try #require(try planner.requestBody(liveImage: liveImage)["messages"] as? [[String: Any]])
        let roles = messages.compactMap { $0["role"] as? String }
        #expect(!zip(roles, roles.dropFirst()).contains { $0 == "user" && $1 == "user" }, "\(roles)")
        return messages
    }

    @Test func correctionsJoinATrailingTextMessage() throws {
        let planner = try ChatPlanner(goal: "Summarize the report", settings: Settings(), apiKey: "")
        _ = planner.correct("use the March report")
        _ = planner.correct("and keep it short")
        let last = try #require(try roles(planner).last)
        #expect(last["content"] as? String == "Summarize the report\nUser correction while running: use the March report"
            + "\nUser correction while running: and keep it short")
    }

    @Test func correctionsJoinATrailingImageMessage() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "Read the window", settings: settings, apiKey: "")
        let call = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"c1","type":"function","function":{"name":"screenshot","arguments":"{}"}}]}}]}"#
        _ = try planner.consume(Data(call.utf8))
        planner.observe(ActionResult("shot", image: Data([1])))
        _ = planner.correct("look at the sidebar")
        let parts = try #require(try roles(planner).last?["content"] as? [[String: Any]])
        #expect(parts.map { $0["type"] as? String } == ["image_url", "text"])
        #expect(parts.last?["text"] as? String == "User correction while running: look at the sidebar")
    }

    @Test func aLiveImageJoinsATrailingCorrection() throws {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        let planner = try ChatPlanner(goal: "Read the window", settings: settings, apiKey: "")
        let call = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"t1","type":"function","function":{"name":"get_ui_tree","arguments":"{}"}}]}}]}"#
        _ = try planner.consume(Data(call.utf8))
        planner.observe(ActionResult("tree"))
        _ = planner.correct("look at the sidebar")
        let parts = try #require(try roles(planner, liveImage: Data([2])).last?["content"] as? [[String: Any]])
        #expect(parts.map { $0["type"] as? String } == ["text", "image_url"])
        _ = try planner.consume(Data(call.utf8), showedWindow: true)
        _ = try roles(planner)
    }

    @Test func aKeyStraddlingTheCorrectionLimitLeavesNoFragment() throws {
        let secret = "ghp_" + String(repeating: "A", count: 36)
        let long = String(repeating: "x ", count: 495) + secret + " and keep the tab"
        let corrections = Corrections()
        corrections.add(long, pointer: nil, local: long)
        let queued = try #require(corrections.pending.first)
        #expect(queued.count <= 1_000 && !queued.contains("ghp_"))
        for loopback in [false, true] {
            let planner = try ChatPlanner(goal: "Open the report", settings: Settings(), apiKey: "")
            let queue = Corrections()
            queue.add(long, pointer: nil, local: long)
            queue.fold(into: planner, loopback: loopback)
            let body = try JSONSerialization.data(withJSONObject: planner.requestBody(liveImage: nil))
            let sent = String(decoding: body, as: UTF8.self)
            #expect(sent.contains("x x") && !sent.contains("ghp_"))
        }
        // A correction within the limit is queued exactly as entered.
        let short = Corrections()
        short.add("use " + secret)
        #expect(short.pending == ["use " + secret])
    }

    @Test func foldedCorrectionsAreVisibleWhileTheirRequestIsInFlight() {
        let run = CorrectableRun([])
        let corrections = Corrections()
        corrections.add("use Safari")
        corrections.fold(into: run)
        #expect(corrections.pending.isEmpty && corrections.sending == ["use Safari"])
        corrections.applied(onEvent: { _ in })
        #expect(corrections.sending.isEmpty)
    }

    @Test func onlyAMovedPointerIsATakeover() throws {
        try Input.checkPointer(expected: .zero, actual: CGPoint(x: 1, y: 1))
        #expect(throws: AgentError.takeover) { try Input.checkPointer(expected: .zero, actual: CGPoint(x: 9, y: 9)) }
        #expect(throws: AgentError.pointerUnavailable) { try Input.checkPointer(expected: .zero, actual: nil) }
    }
}
