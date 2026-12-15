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
    var onFailure: @Sendable () -> Void = {}
    var active = false
    var stopped = false
    var revoked = false
    var inspectionFailed = false
    var refreshes = [Bool]()

    init(_ actions: [Action]) {
        script = actions
        settings.vision = true
        settings.liveVision = true
    }

    func start() { active = true }
    func take(refresh: Bool) throws -> LiveFrame? {
        refreshes.append(refresh)
        guard !frames.isEmpty, let value = frames.removeFirst() else { return nil }
        return LiveFrame(jpeg: Data([value]), size: FrameSize(width: 448, height: 252),
                         capturedAt: UInt64(value), selectionMS: 1, encodeMS: 2)
    }
    func validate() throws { if revoked { throw AgentError.recordingDenied } }
    func stop() { stopped = true; active = false; frames.removeAll() }

    func next() async throws -> Action { try await next(liveImage: nil) }
    func next(liveImage: Data?) async throws -> Action {
        requests.append(liveImage)
        guard !script.isEmpty else { throw AgentError.invalidResponse }
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) {}
    func context(for action: Action) -> String { "Test (20)" }
    func execute(_ action: Action) -> ActionResult {
        executed.append(action)
        return ActionResult("fixture", failed: inspectionFailed)
    }

    func run(review: @escaping Approval = { _, _ in true }) async -> Bool {
        await AgentLoop.run(planner: self, executor: self, settings: settings, live: self, onEvent: { _ in }) {
            self.approvals.append($0)
            return await review($0, $1)
        }
    }
}

@MainActor
struct LiveLoopTests {
    @Test func everySelectedImageNeedsApprovalAndGoesToOneRequest() async {
        let fixture = LiveFixture([.getUITree, .wait(milliseconds: 1), .listApps, .screenshot, .done("read")])
        fixture.frames = [1, nil, 2, 3]
        let success = await fixture.run()
        #expect(success && fixture.stopped)
        #expect(fixture.requests == [nil, Data([1]), nil, Data([2]), Data([3])])
        #expect(fixture.approvals == [.getUITree, .screenshot, .screenshot, .screenshot])
        #expect(fixture.refreshes == [false, false, false, true])
        #expect(fixture.executed == [.getUITree, .wait(milliseconds: 1), .listApps])
    }

    @Test func denialRevocationAndCancellationDuringReviewSendNothing() async {
        for mode in ["declined", "revoked", "cancelled", "streamError"] {
            let fixture = LiveFixture([.getUITree, .done("read")])
            let success = await fixture.run { action, _ in
                if action == .getUITree { return true }
                if mode == "revoked" { fixture.revoked = true }
                if mode == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
                if mode == "streamError" { fixture.onFailure() }
                return mode != "declined"
            }
            #expect(!success && fixture.stopped)
            #expect(fixture.approvals == [.getUITree, .screenshot])
            #expect(fixture.requests == [nil])
        }
    }

    @Test func inspectionRequiredAndNoFallbackToDisplay() async {
        for first in [Action.getUITree, .screenshot] {
            let fixture = LiveFixture([first, .done("unexpected")])
            fixture.inspectionFailed = true
            let success = await fixture.run()
            #expect(!success && fixture.stopped)
            #expect(fixture.refreshes.isEmpty && !fixture.executed.contains(.screenshot))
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
