import ApplicationServices
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import Testing
@testable import TandemCore

struct LiveCaptureTests {
    @Test func titleChangesKeepTheSameAXWindowButReplacementStopsCapture() {
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 300)
        let element = AXUIElementCreateApplication(12)
        let original = WindowTarget(pid: 12, bounds: bounds, title: "Untitled", element: element)
        var renamed = WindowTarget(pid: 12, bounds: bounds, title: "Renamed", element: element)
        #expect(original.stillMatches(renamed))
        renamed.element = AXUIElementCreateApplication(13)
        #expect(!original.stillMatches(renamed))
        #expect(!original.stillMatches(nil))
    }

    @Test func requiresOneMatchingWindowAndExcludesSelf() throws {
        let bounds = CGRect(x: -1000, y: 55, width: 800, height: 500)
        let target = WindowTarget(pid: 12, bounds: bounds, title: "Document")
        let other = WindowTarget(pid: 13, bounds: bounds, title: target.title)
        let moved = WindowTarget(pid: 12, bounds: bounds.offsetBy(dx: 10, dy: 0), title: target.title)
        let wrongTitle = WindowTarget(pid: 12, bounds: bounds, title: "Other")
        let untitled = WindowTarget(pid: 12, bounds: bounds, title: nil)
        let own = WindowTarget(pid: ProcessInfo.processInfo.processIdentifier, bounds: bounds, title: nil)
        #expect(try target.uniqueMatch(in: [other, wrongTitle, moved, target]) == 3)
        #expect(try target.uniqueMatch(in: [untitled]) == 0)
        #expect(try target.uniqueMatch(in: [wrongTitle, moved, other]) == 0)
        #expect(throws: AgentError.windowChanged) { try target.uniqueMatch(in: [moved, other]) }
        #expect(throws: AgentError.windowChanged) { try target.uniqueMatch(in: [target, target]) }
        #expect(throws: AgentError.windowChanged) { try target.uniqueMatch(in: [target, untitled]) }
        #expect(throws: AgentError.windowChanged) { try own.uniqueMatch(in: [own]) }
    }

    @Test func queuedFramesKeepOnlyTheNewestSelectedJPEG() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync {
            try output.process(buffer(32), at: 1)
            try output.process(buffer(200), at: 2)
            try output.process(buffer(200), at: 3)
        }
        let frame = try await output.next(after: 0)
        #expect(frame.capturedAt == 2)
        let source = try #require(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 130 && image.height == 72)
        #expect(frame.size == FrameSize(width: image.width, height: image.height))
        await output.finish()
    }

    @Test func stopDiscardsAnUnreadFrame() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        await output.finish()
        await #expect(throws: AgentError.captureFailed) { try await output.next(after: 0) }
    }

    @Test @MainActor func didStopWithErrorDiscardsFramesAndReportsPermissionLoss() async throws {
        var reasons = [AgentError]()
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { reasons.append($0) })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        let denied = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        output.didStopWithError(denied)
        output.didStopWithError(AgentError.captureFailed)
        await #expect(throws: AgentError.recordingDenied) { try await output.next(after: 0) }
        await output.finish()
        #expect(reasons == [.recordingDenied])
    }

    @Test func timeoutClosesTheSourceAndReleasesTheWait() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        // The unread image is still buffered, but its capture time predates the request.
        await #expect(throws: AgentError.frameTimeout) { try await output.next(after: 2, timeout: .milliseconds(10)) }
        await #expect(throws: AgentError.frameTimeout) { try await output.latest() }
        await #expect(throws: AgentError.frameTimeout) { try await output.next(after: 2) }
    }

    @Test func arrivingFrameWinsOverItsDeadlineAndTheNextWaitStillWorks() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in Issue.record("Unexpected timeout") })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        let first = try await output.next(after: 0, timeout: .nanoseconds(0))
        try output.queue.sync { try output.process(buffer(200), at: 2) }
        let second = try await output.next(after: first.capturedAt)
        #expect(second.capturedAt == 2)
        await output.finish()
    }

    @Test func staticWindowHasNoPendingChangeAndNewPixelsAreConsumedOnce() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        #expect(try await output.nextSelected(after: 0)?.capturedAt == 1)
        #expect(try await output.nextSelected(after: 1) == nil)
        try output.queue.sync { try output.process(buffer(200), at: 2) }
        #expect(try await output.nextSelected(after: 1)?.capturedAt == 2)
        #expect(try await output.nextSelected(after: 2) == nil)
        await output.finish()
    }

    @Test func cancellingARegisteredWaitAllowsAnotherRead() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        await withThrowingTaskGroup(of: LiveFrame.self) { group in
            // The second reader's rejection proves the other wait is registered.
            for _ in 0..<2 {
                group.addTask { try await output.next(after: 0) }
            }
            await #expect(throws: AgentError.captureFailed) { try await group.next() }
            group.cancelAll()
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        #expect(try await output.next(after: 0, timeout: .nanoseconds(0)).capturedAt == 1)
        await output.finish()
    }

    #if compiler(>=6.1)
    @Test @available(macOS 15.4, *)
    func cancelledReaderWaitsForResetBeforeAnImmediateRetry() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        let readerQueue = DispatchQueue(label: "tandem.test.reader")
        let completed = DispatchSemaphore(value: 0)
        let reader = Task(executorPreference: readerQueue) {
            defer { completed.signal() }
            return try await output.next(after: 0)
        }

        readerQueue.sync {} // Enqueue the wait on the capture queue before the canceller.
        let canceller = Task(executorPreference: output.queue) {
            readerQueue.sync {} // Let the registered reader suspend in stream.first.
            reader.cancel()
            // The reader can resume, but can't finish cleanup while we hold the capture queue.
            readerQueue.sync {
                #expect(completed.wait(timeout: .now()) == .timedOut)
            }
        }
        await #expect(throws: CancellationError.self) { try await reader.value }
        let sample = Task(executorPreference: output.queue) { try output.process(buffer(32), at: 1) }
        #expect(try await output.next(after: 0).capturedAt == 1)
        try await sample.value
        await canceller.value
        await output.finish()
    }
    #endif

    @Test func refreshDiscardsUnreadFrameEvenForAnOlderCursor() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        await output.refresh(after: 2)
        #expect(try await output.latest() == 0)
        await #expect(throws: AgentError.frameTimeout) {
            try await output.next(after: 0, timeout: .nanoseconds(0))
        }
    }

    @Test func refreshRejectsQueuedFramesAndAcceptsNewUnchangedPixels() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync { try output.process(buffer(32), at: 1) }
        let first = try await output.next(after: 0)
        #expect(first.capturedAt == 1)
        await output.refresh(after: 3)
        try output.queue.sync {
            try output.process(buffer(200), at: 2)
            try output.process(buffer(32), at: 4)
        }
        let fresh = try await output.next(after: 3)
        #expect(fresh.capturedAt == 4)
        await output.finish()
    }

    @Test func selectsAChangeConfinedToTheBottomRightQuadrant() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: { _ in })
        try output.queue.sync {
            try output.process(buffer(32), at: 1)
            try output.process(buffer(32, quadrant: true), at: 2)
        }
        #expect(try await output.next(after: 0).capturedAt == 2)
        await output.finish()
    }

    @Test func scaleReadsTheBottomRightQuadrantAcrossPaddedRows() throws {
        let pixels = try buffer(32, quadrant: true)
        #expect(CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) > 130)
        let grid = try FrameOutput.grid(pixels)
        #expect(grid[8 * 64 + 52] == 32)
        #expect(grid[52 * 64 + 8] == 32)
        #expect(grid[52 * 64 + 52] == 200)
    }

    private func buffer(_ luma: UInt8, quadrant: Bool = false) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes = [kCVPixelBufferBytesPerRowAlignmentKey: 256] as CFDictionary
        let status = CVPixelBufferCreate(nil, 130, 72, format, attributes, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer,
              CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { throw AgentError.captureFailed }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane))
            for y in 0..<CVPixelBufferGetHeightOfPlane(pixelBuffer, plane) {
                let row = base + y * CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane)
                memset(row, plane == 0 ? Int32(luma) : 128, 130)
                if quadrant && plane == 0 && y >= 36 { memset(row + 65, 200, 65) }
            }
        }
        return pixelBuffer
    }
}
