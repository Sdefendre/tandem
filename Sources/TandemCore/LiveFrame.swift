import Accelerate
import CoreImage
import ImageIO
import ScreenCaptureKit

struct LiveFrame: Sendable {
    let jpeg: Data
    let size: FrameSize
    let capturedAt: UInt64
    let selectionMS: Double
    let encodeMS: Double
}

// ScreenCaptureKit invokes the sample handler on queue. All selector state stays there.
final class FrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "tandem.capture")
    private let channel = AsyncThrowingStream.makeStream(of: LiveFrame.self, bufferingPolicy: .bufferingNewest(1))
    var frames: AsyncThrowingStream<LiveFrame, Error> { channel.stream }
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let options: LiveVisionOptions
    private var selector: FrameSelector
    private var latestTime: UInt64 = 0
    private var stopped = false
    private let onFailure: @Sendable () -> Void

    init(options: LiveVisionOptions, onFailure: @escaping @Sendable () -> Void) {
        self.options = options
        self.onFailure = onFailure
        selector = FrameSelector(threshold: options.threshold)
    }

    func latest() throws -> UInt64 {
        try queue.sync {
            guard !stopped else { throw AgentError.captureFailed }
            return latestTime
        }
    }

    func refresh(after time: UInt64) {
        queue.sync { selector.requireFresh(after: time) }
    }

    func next(after time: UInt64) async throws -> LiveFrame {
        let timer = Task {
            try await Task.sleep(for: .seconds(5))
            channel.continuation.finish(throwing: AgentError.frameTimeout)
        }
        defer { timer.cancel() }
        for try await frame in frames where frame.capturedAt > time { return frame }
        try Task.checkCancellation()
        throw AgentError.captureFailed
    }

    func finish() {
        queue.sync {
            stopped = true
            channel.continuation.finish()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.fail() }
    }

    private func fail() {
        guard !stopped else { return }
        stopped = true
        channel.continuation.finish(throwing: AgentError.captureFailed)
        onFailure()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stopped, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let time = info[.displayTime] as? UInt64, let buffer = sampleBuffer.imageBuffer else { return }
        let dirty = (info[.dirtyRects] as? [NSValue]).map { !$0.isEmpty }
        do { try process(buffer, at: time, dirty: dirty) }
        catch { fail() }
    }

    func process(_ buffer: CVPixelBuffer, at time: UInt64, dirty: Bool?) throws {
        let luma = try Self.grid(buffer)
        guard selector.select(luma, at: time, dirty: dirty) else { return }
        let selected = mach_absolute_time()
        let image = CIImage(cvPixelBuffer: buffer)
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                                    options: [quality: options.jpegQuality])
        else { throw AgentError.captureFailed }
        let encoded = mach_absolute_time()
        let size = FrameSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let frame = LiveFrame(jpeg: jpeg, size: size, capturedAt: time,
                              selectionMS: Self.ms(time, selected), encodeMS: Self.ms(selected, encoded))
        latestTime = time
        channel.continuation.yield(frame)
    }

    private static func ms(_ start: UInt64, _ end: UInt64) -> Double {
        CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(end - min(start, end))) * 1000
    }

    private static func grid(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw AgentError.captureFailed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { throw AgentError.captureFailed }
        var source = vImage_Buffer(data: base, height: UInt(CVPixelBufferGetHeightOfPlane(buffer, 0)),
                                   width: UInt(CVPixelBufferGetWidthOfPlane(buffer, 0)),
                                   rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
        let side = FrameSelector.side
        var grid = [UInt8](repeating: 0, count: side * side)
        let status = grid.withUnsafeMutableBytes { bytes in
            var small = vImage_Buffer(data: bytes.baseAddress, height: UInt(side), width: UInt(side), rowBytes: side)
            return vImageScale_Planar8(&source, &small, nil, vImage_Flags(kvImageNoFlags))
        }
        guard status == kvImageNoError else { throw AgentError.captureFailed }
        return grid
    }
}
