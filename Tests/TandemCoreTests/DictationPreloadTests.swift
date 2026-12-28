import ApplicationServices
import Foundation
import Testing
@testable import TandemCore

struct CursorTrajectoryTests {
    @Test func precedingSampleOnlyAndMaxAge() {
        let start = ContinuousClock.now
        let next = start + .milliseconds(50)
        let point = CGPoint(x: -80, y: 125)
        var trail = CursorTrajectoryLog()
        #expect(trail.position(at: start) == nil)
        trail.record(.zero, at: start)
        trail.record(point, at: next)
        #expect(trail.position(at: start - .milliseconds(1)) == nil)
        #expect(trail.position(at: next - .milliseconds(1)) == .zero)
        #expect(trail.position(at: next) == point)
        #expect(trail.position(at: next + .milliseconds(200)) == point)
        #expect(trail.position(at: next + .milliseconds(201)) == nil)
    }

    @Test func capacityAndTimeWindowEvictOldSamples() {
        let start = ContinuousClock.now
        var trail = CursorTrajectoryLog(capacity: 3, window: .seconds(1))
        for i in 0...8 {
            trail.record(CGPoint(x: i, y: 0), at: start + .milliseconds(i * 100))
        }
        #expect(trail.position(at: start + .milliseconds(500)) == nil)
        #expect(trail.position(at: start + .milliseconds(650))?.x == 6)
        trail.record(.zero, at: start + .seconds(2))
        #expect(trail.position(at: start + .milliseconds(800)) == nil)
        #expect(trail.position(at: start + .seconds(2)) == .zero)
    }

    @Test func pointingWordsAndBoundaries() {
        for (text, phrase) in [
            ("THIS!", "this"), ("What is this?", "this"), ("What does this do?", "this"), ("Click this one.", "this one"),
            ("Paste RIGHT here", "right here"), ("Here", "here"), ("put it here", "here"), ("look over here.", "over here"),
            ("That button on the left", "that button"), ("Open that link", "that link"),
            ("Select that one", "that one"), ("press this button, please", "this button")
        ] {
            #expect(DeicticPointerResolver.phrase(in: text) == phrase)
        }
        for text in ["this is fine", "this morning", "here's the thing", "Here’s why", "here we go",
                     "I was here", "somewhere", "click hereafter", "click this_one", "that buttoned coat",
                     "I think that we can", "open Calendar", ""] {
            #expect(DeicticPointerResolver.phrase(in: text) == nil)
        }
    }
}

@MainActor
private final class PointerFixture {
    var time = ContinuousClock.now
    var pid: pid_t = 42
    let tree = snapshot([])
    lazy var window = WindowID(tree.window)
    var cursor = CGPoint(x: 12, y: 28)
    var samples = 0
    var onSample: ((CGPoint) -> Void)?
    var hits = [CGPoint]()
    var overlay: WindowID?
    var label = "Save"
    var role = "AXButton"
    var subrole = "AXExample"
    var frame = CGRect(x: 10, y: 20, width: 80, height: 30)
    var control: AXUIElement? = AXUIElementCreateApplication(60_001)
    lazy var cache = AXLiveCache(cachesUnobserved: true, now: { [unowned self] in time },
                                focused: { [unowned self] in (pid, window) }, read: { [unowned self] _ in tree })

    func start() -> DictationPreload {
        let session = DictationPreload(cache: cache, now: { self.time }, pointer: {
            self.samples += 1
            self.onSample?(self.cursor)
            return self.cursor
        }, hitTest: { point, expectedWindow, scope in
            self.hits.append(point)
            let topWindow: WindowID
            switch scope {
            case .systemWide: topWindow = self.overlay ?? self.window
            case .application(let pid):
                guard pid == self.pid else { return nil }
                topWindow = self.window
            }
            guard topWindow == expectedWindow, let control = self.control else { return nil }
            return PointerElement(role: self.role, subrole: self.subrole, label: self.label,
                                  frame: self.frame, identity: control)
        })
        session.start()
        return session
    }
}

@MainActor
struct DictationPreloadTests {
    @Test(.timeLimit(.minutes(1))) func firstPartialPinsHitDespiteLaterMovement() async throws {
        let fixture = PointerFixture()
        let session = fixture.start()
        let first = fixture.cursor
        fixture.time += .milliseconds(30)
        session.heard("click this")
        fixture.cursor = .zero
        fixture.time += .milliseconds(80)
        let moved = AsyncStream<CGPoint>.makeStream()
        fixture.onSample = { moved.continuation.yield($0) }
        var positions = moved.stream.makeAsyncIterator()
        try #require(await positions.next() == .zero)
        session.heard("click this one")
        session.heard("Click this one, please.")
        let context = try #require(session.finish(.submitted))
        #expect(context.phrase == "this one" && context.point == first)
        #expect(context.element.role == "AXButton" && context.element.subrole == "AXExample")
        #expect(context.element.label == "Save")
        #expect(context.element.frame == CGRect(x: 10, y: 20, width: 80, height: 30))
        #expect(fixture.hits.allSatisfy { $0 == first })
    }

    @Test func noTargetForOrdinarySpeechStaleSamplesOrRevisions() {
        let fixture = PointerFixture()
        let session = fixture.start()
        session.heard("This is fine")
        #expect(fixture.hits.isEmpty)
        session.heard("Click this one")
        session.heard("Click Save")
        #expect(session.finish(.submitted) == nil)
        let stale = fixture.start()
        fixture.time += .seconds(1)
        stale.heard("here")
        #expect(stale.finish(.submitted) == nil)
    }

    @Test func onlyFreshWarmupsSurviveSubmission() async throws {
        for change in ["none", "app", "window", "generation", "age", "abort"] {
            let f = PointerFixture()
            let warmup = try #require(f.cache.warmFrontmost())
            await warmup.task.value
            #expect(f.cache.cached(42) != nil)
            switch change {
            case "app": f.pid += 1
            case "window": f.window = WindowID(tag: 2)
            case "generation": f.cache.invalidate(42)
            case "age": f.time += .milliseconds(1500)
            default: break
            }
            f.cache.finish(warmup, submitted: change != "abort")
            #expect((f.cache.cached(42) != nil) == (change == "none"))
        }
    }

    @Test func initialCaptureDoesNotReachThroughAnOverlay() {
        let f = PointerFixture()
        f.overlay = WindowID(tag: 2)
        let session = f.start()
        session.heard("this one")
        f.overlay = nil
        #expect(session.finish(.submitted) == nil)
    }

    @Test func expandedPanelDoesNotObscureTheCapturedControlDuringReview() async throws {
        let f = PointerFixture()
        let session = f.start()
        session.heard("Explain this one")
        let pointer = try #require(session.finish(.submitted))
        f.overlay = WindowID(tag: 2) // Tandem now covers the point without taking focus.
        let planner = try ChatPlanner(goal: "Explain this one", settings: Settings(), apiKey: "")
        try await planner.include(pointer, executor: Fixture([])) { _, _, _ in true }
        let body = String(decoding: try planner.body(), as: UTF8.self)
        #expect(body.contains("Pointer context") && body.contains("Save"))
    }

    @Test func overlayCannotHideChangesToTheOriginalControl() throws {
        let f = PointerFixture()
        let session = f.start()
        session.heard("that button")
        let pointer = try #require(session.finish(.submitted))
        f.overlay = WindowID(tag: 2)
        #expect(pointer.isCurrent())
        f.label = "Delete"
        #expect(!pointer.isCurrent())
        f.label = "Save"
        f.frame.origin.x += 1 // Even a move that still contains the point invalidates it.
        #expect(!pointer.isCurrent())
        f.frame.origin.x -= 1
        f.role = "AXLink"
        #expect(!pointer.isCurrent())
        f.role = "AXButton"
        f.subrole = "AXSecureTextField"
        #expect(!pointer.isCurrent())
        f.subrole = "AXExample"
        #expect(pointer.isCurrent())
        f.control = AXUIElementCreateApplication(60_002)
        #expect(!pointer.isCurrent())
        f.control = nil
        #expect(!pointer.isCurrent())
    }

    @Test func targetChangesDropTheHitBeforeSubmit() {
        for change in ["app", "window", "generation", "label"] {
            let f = PointerFixture()
            let session = f.start()
            session.heard("that button")
            switch change {
            case "app": f.pid += 1
            case "window": f.window = WindowID(tag: 2)
            case "generation": f.cache.invalidate(f.pid)
            default: f.label = "Delete"
            }
            #expect(session.finish(.submitted) == nil)
        }
    }

    @Test func abortCancelsSamplingAndRejectsLateSpeechAndReads() async throws {
        let f = PointerFixture()
        let session = f.start()
        session.heard("this one")
        session.finish(.cancelled)
        let samples = f.samples, hits = f.hits
        try await Task.sleep(for: .milliseconds(125))
        session.heard("right here")
        #expect(session.finish(.submitted) == nil)
        #expect(f.cache.cached(42) == nil && f.samples == samples && f.hits == hits)
        let next = f.start()
        next.heard("Open Mail")
        #expect(next.finish(.submitted) == nil)
    }

    @Test func draftReleasesTheTreeAndStopsSamplingButKeepsARecheckableHit() async throws {
        let f = PointerFixture()
        let session = f.start()
        _ = await f.cache.snapshot(for: f.pid)
        #expect(f.cache.cached(f.pid) != nil)
        session.heard("that link")
        let pointer = try #require(session.finish(.draft))
        let samples = f.samples
        session.start() // A late on-device start callback cannot restart a finished session.
        try await Task.sleep(for: .milliseconds(125))
        #expect(f.samples == samples && f.cache.cached(f.pid) == nil)
        #expect(pointer.isCurrent() && pointer.matches("Open that link"))
        f.label = "Another link"
        #expect(!pointer.isCurrent())
    }

    @Test func abortCancelsAnInFlightTraversalEvenIfItReturnsASnapshot() async throws {
        let tree = snapshot([])
        let started = AsyncStream<Void>.makeStream()
        let completed = AsyncStream<Bool>.makeStream()
        let cache = AXLiveCache(cachesUnobserved: true, focused: { (42, WindowID(tree.window)) }, read: { _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(2))
            completed.continuation.yield(Task.isCancelled)
            return tree
        })
        let session = DictationPreload(cache: cache, now: { .now }, pointer: { .zero }, hitTest: { _, _, _ in nil })
        session.start()
        var reading = started.stream.makeAsyncIterator()
        _ = await reading.next()
        session.finish(.cancelled)
        var result = completed.stream.makeAsyncIterator()
        #expect(await result.next() == true)
        #expect(cache.cached(42) == nil)
    }

    @Test func correctionKeepsPointerOutOfTheDraftAndDropsItOnDiscard() throws {
        let f = PointerFixture()
        let session = f.start()
        session.heard("that one")
        let pointer = try #require(session.finish(.submitted))
        let queue = Corrections()
        let planner = try ChatPlanner(goal: "Read the form", settings: Settings(), apiKey: "")
        queue.add("that one", pointer: pointer)
        queue.discard(at: 0, "that one")
        queue.add("use Save")
        #expect(queue.fold(into: planner) == nil)
        queue.add("that one", pointer: pointer)
        #expect(queue.pending == ["that one"])
        #expect(queue.fold(into: planner)?.point == pointer.point)
        #expect(queue.drain() == ["use Save", "that one"])
        #expect(queue.fold(into: planner) == nil)
    }

    @Test func onlyReviewedRedactedPointerTextJoinsTheRequest() async throws {
        let f = PointerFixture()
        f.label += " " + Fake.openAI
        let session = f.start()
        session.heard("that button")
        let context = try #require(session.finish(.submitted))
        #expect(!context.element.label.contains(Fake.openAI))
        #expect(PointerElement(role: "AXTextField", subrole: "AXSecureTextField", label: "private", frame: .zero) == nil)
        let planner = try ChatPlanner(goal: "that button", settings: Settings(), apiKey: "")
        let executor = Fixture([])
        let original = try planner.body()
        #expect(!String(decoding: original, as: UTF8.self).contains("Pointer context"))
        try await planner.include(context, executor: executor) { action, _, _ in
            #expect(action == .getUITree)
            return true
        }
        let body = String(decoding: try planner.body(), as: UTF8.self)
        #expect(body.contains("Pointer context") && body.contains("Save") && body.contains("API_KEY"))
        #expect(!body.contains(Fake.openAI) && !body.contains("image_url"))
        #expect(executor.actions.isEmpty)
    }

    @Test func disabledDeclinedAndChangedTargetsAreNeverShared() async throws {
        let f = PointerFixture()
        let session = f.start()
        session.heard("that link")
        let context = try #require(session.finish(.submitted))
        let executor = Fixture([])
        var settings = Settings()
        settings.allowedTools = ["wait"]
        let restricted = try ChatPlanner(goal: "that link", settings: settings, apiKey: "")
        try await restricted.include(context, executor: executor) { _, _, _ in Issue.record("Unexpected review"); return true }
        #expect(!String(decoding: try restricted.body(), as: UTF8.self).contains("Pointer context"))
        let planner = try ChatPlanner(goal: "that link", settings: Settings(), apiKey: "")
        await #expect(throws: AgentError.declined) {
            try await planner.include(context, executor: executor) { _, _, _ in false }
        }
        await #expect(throws: AgentError.windowChanged) {
            try await planner.include(context, executor: executor) { _, _, _ in f.label = "Changed"; return true }
        }
        #expect(!String(decoding: try planner.body(), as: UTF8.self).contains("Pointer context"))
    }
}
