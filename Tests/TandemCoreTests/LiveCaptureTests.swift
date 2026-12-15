import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import TandemCore

struct LiveCaptureTests {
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
        #expect(throws: AgentError.windowChanged) { try target.uniqueMatch(in: [wrongTitle, moved, other]) }
        #expect(throws: AgentError.windowChanged) { try target.uniqueMatch(in: [target, untitled]) }
        #expect(throws: AgentError.windowChanged) { try own.uniqueMatch(in: [own]) }
    }

    @Test func queuedFramesKeepOnlyTheNewestSelectedJPEG() async throws {
        let output = FrameOutput(options: LiveVisionOptions(), onFailure: {})
        try output.queue.sync {
            try output.process(buffer(32), at: 1, dirty: nil)
            try output.process(buffer(200), at: 2, dirty: true)
            try output.process(buffer(200), at: 3, dirty: false)
        }
        output.finish()
        var frames = [LiveFrame]()
        for try await frame in output.frames { frames.append(frame) }
        #expect(frames.count == 1)
        let frame = try #require(frames.first)
        #expect(frame.capturedAt == 2)
        let source = try #require(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 130 && image.height == 72)
        #expect(frame.size == FrameSize(width: image.width, height: image.height))
    }

    private func buffer(_ luma: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let status = CVPixelBufferCreate(nil, 130, 72, format, nil, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer,
              CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { throw AgentError.captureFailed }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane))
            for y in 0..<CVPixelBufferGetHeightOfPlane(pixelBuffer, plane) {
                memset(base + y * CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane), plane == 0 ? Int32(luma) : 128, 130)
            }
        }
        return pixelBuffer
    }
}
