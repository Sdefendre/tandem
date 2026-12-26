import Foundation
import Testing
@testable import TandemCore

@MainActor
private final class LiveFixture: LiveSource, Executor, LivePlanner {
    var settings = Settings()
    var script: [Action]
    var frames: [UInt8?] = [1]
    var requests = [Data?]()
    var approvals = [Action]()
    var executed = [Action]()
    var onFailure: CaptureFailure = { _ in }
    var active = false
    var stopped = false
    var revoked = false
    var inspectionFailed = false
    var staticImage: UInt8?
    var starts = 0
    var trace = [String]()
    var reason = ""
    var corrected = [String]()
    var validations = 0
    var failAtValidation = Int.max
    var duringExecution: () -> Void = {}

    init(_ actions: [Action]) {
        script = actions
        settings.vision = true
        settings.liveVision = true
    }

    func start() {
        starts += 1
        active = true
        if let staticImage { frames = [staticImage] }
    }
    func nextFrame() throws -> LiveFrame? {
        guard !frames.isEmpty, let value = frames.removeFirst() else { return nil }
        return LiveFrame(jpeg: Data([value]), size: FrameSize(width: 448, height: 252),
                         capturedAt: UInt64(value), selectionMS: 1, encodeMS: 2)
    }
    func validate() throws {
        validations += 1
        if revoked || validations >= failAtValidation { throw AgentError.recordingDenied }
    }
    func stop() { stopped = true; active = false }

    func next() async throws -> Action { try await next(liveImage: nil) }
    func next(liveImage: Data?) async throws -> Action {
        trace.append(liveImage == nil ? "request" : "image request")
        requests.append(liveImage)
        guard !script.isEmpty else { throw AgentError.invalidResponse }
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) { trace.append(result.text) }
    func correct(_ text: String) -> Bool { trace.append("correct: " + text); return true }
    func context(for action: Action) -> String { "Test (20)" }
    func execute(_ action: Action) -> ActionResult {
        executed.append(action)
        duringExecution()
        return ActionResult("fixture", failed: inspectionFailed)
    }

    func run(corrections: Corrections? = nil, review: @escaping Approval = { _, _, _ in true }) async -> Bool {
        await AgentLoop.run(planner: self, executor: self, settings: settings, live: self, corrections: corrections, onEvent: {
            if case .stopped(let reason) = $0 { self.reason = reason }
            if case .corrected(let text) = $0 { self.corrected.append(text) }
        }) {
            self.approvals.append($0)
            return await review($0, $1, $2)
        }
    }
}

@MainActor
struct LiveLoopTests {
    @Test func failedValidationLeavesTheCorrectionQueuedAndUnapplied() async {
        let fixture = LiveFixture([.getUITree, .done("read")])
        let corrections = Corrections()
        fixture.duringExecution = { corrections.add("look at the second tab") }
        // The first validation is the approved frame's. The run's own check fails next.
        fixture.failAtValidation = 2
        #expect(await fixture.run(corrections: corrections) == false)
        #expect(fixture.reason == AgentError.recordingDenied.localizedDescription)
        #expect(fixture.requests == [nil], "No planner request after the failed validation")
        #expect(fixture.trace.allSatisfy { !$0.hasPrefix("correct") })
        #expect(fixture.corrected.isEmpty)
        #expect(corrections.drain() == ["look at the second tab"])
    }

    @Test func benchmarkStreamFailureInterruptsApprovalAndPreservesTheCause() async {
        let fixture = LiveFixture([])
        await #expect(throws: AgentError.recordingDenied) {
            try await VisionBenchmark.capture(live: fixture, settings: fixture.settings, executor: fixture) { action, _, _ in
                #expect(action == .screenshot)
                fixture.onFailure(.recordingDenied)
                #expect(Task.isCancelled)
                return false
            }
        }
        #expect(fixture.stopped && !fixture.active)
    }

    @Test func staticWindowRefreshStartsANewStreamAndReviewsItsFirstFrame() async {
        let fixture = LiveFixture([.getUITree, .screenshot, .done("read")])
        fixture.staticImage = 7
        let success = await fixture.run()
        #expect(success && fixture.stopped)
        #expect(fixture.starts == 2)
        #expect(fixture.requests == [nil, Data([7]), Data([7])])
        #expect(fixture.approvals == [.getUITree, .screenshot, .screenshot])
        #expect(fixture.trace == ["request", "fixture", "image request",
                                  "Fresh inspected window image attached.", "image request"])
    }

    @Test func missingRefreshDoesNotClaimAnImageOrSendAnotherRequest() async {
        let fixture = LiveFixture([.getUITree, .screenshot, .done("unexpected")])
        let success = await fixture.run()
        #expect(!success && fixture.stopped)
        #expect(fixture.reason == AgentError.frameTimeout.localizedDescription)
        #expect(fixture.trace == ["request", "fixture", "image request"])
        #expect(fixture.approvals == [.getUITree, .screenshot])
    }

    @Test func everySelectedImageNeedsApprovalAndGoesToOneRequest() async {
        let fixture = LiveFixture([.getUITree, .wait(milliseconds: 1), .listApps, .screenshot, .done("read")])
        fixture.frames = [1, nil, 2, 3]
        let success = await fixture.run()
        #expect(success && fixture.stopped)
        #expect(fixture.requests == [nil, Data([1]), nil, Data([2]), Data([3])])
        #expect(fixture.approvals == [.getUITree, .screenshot, .screenshot, .screenshot])
        #expect(fixture.starts == 1) // The pending change triggered a fresh capture.
        #expect(fixture.executed == [.getUITree, .wait(milliseconds: 1), .listApps])
    }

    @Test func correctionInterruptsFrameReviewWithoutSharingTheFrame() async {
        let fixture = LiveFixture([.getUITree, .done("No image needed.")])
        let corrections = Corrections()
        let success = await fixture.run(corrections: corrections) { action, _, _ in
            if action == .getUITree { return true }
            corrections.add("Skip the image")
            return false
        }
        #expect(success && fixture.stopped)
        #expect(fixture.corrected == ["Skip the image"])
        #expect(fixture.requests == [nil, nil])
    }

    @Test func denialRevocationAndCancellationDuringReviewSendNothing() async {
        for mode in ["declined", "revoked", "cancelled", "streamError"] {
            let fixture = LiveFixture([.getUITree, .done("read")])
            let success = await fixture.run { action, _, _ in
                if action == .getUITree { return true }
                if mode == "revoked" { fixture.revoked = true }
                if mode == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
                if mode == "streamError" { fixture.onFailure(.captureFailed) }
                return mode != "declined"
            }
            #expect(!success && fixture.stopped)
            #expect(fixture.approvals == [.getUITree, .screenshot])
            #expect(fixture.requests == [nil])
            if mode == "streamError" { #expect(fixture.reason == AgentError.captureFailed.localizedDescription) }
            if mode == "cancelled" { #expect(fixture.reason == "Cancelled.") }
        }
    }

    @Test func lateFailureDoesNotReplaceCancellation() async {
        let fixture = LiveFixture([.getUITree, .done("unexpected")])
        let success = await fixture.run { action, _, _ in
            if action == .screenshot {
                withUnsafeCurrentTask { $0?.cancel() }
                fixture.onFailure(.captureFailed)
            }
            return true
        }
        #expect(!success && fixture.reason == "Cancelled.")
    }

    @Test func inspectionRequiredAndNoFallbackToDisplay() async {
        for first in [Action.getUITree, .screenshot] {
            let fixture = LiveFixture([first, .done("unexpected")])
            fixture.inspectionFailed = true
            let success = await fixture.run()
            #expect(!success && fixture.stopped)
            #expect(fixture.starts == 0 && !fixture.executed.contains(.screenshot))
            #expect(fixture.requests == [nil])
        }
    }

    @Test func disabledScreenshotStopsBeforePlanning() async {
        let fixture = LiveFixture([.getUITree])
        fixture.settings.allowedTools = ["get_ui_tree"]
        let success = await fixture.run()
        #expect(!success && fixture.requests.isEmpty && fixture.approvals.isEmpty)
    }
}
