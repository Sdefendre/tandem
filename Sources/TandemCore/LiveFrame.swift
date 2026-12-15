import Accelerate
import CoreImage
import ImageIO
import ScreenCaptureKit

typealias CaptureFailure = @MainActor @Sendable (AgentError) -> Void

extension AgentError {
    static func capture(_ error: Error) -> AgentError {
        if let known = error as? AgentError { return known }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.Code.userDeclined.rawValue {
            return .recordingDenied
        }
        return .captureFailed
    }
}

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
    private typealias Frames = AsyncThrowingStream<LiveFrame, Error>
    private var channel: (stream: Frames, continuation: Frames.Continuation)? =
        Frames.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let options: LiveVisionOptions
    private var selector: FrameSelector
    private var latestTime: UInt64 = 0
    private var waitID: UUID?
    private var failure: AgentError?
    private var failureNotification: Task<Void, Never>?
    private let onFailure: CaptureFailure

    init(options: LiveVisionOptions, onFailure: @escaping CaptureFailure) {
        self.options = options
        self.onFailure = onFailure
        selector = FrameSelector(threshold: options.threshold)
    }

    private func queued<T: Sendable>(_ body: @escaping @Sendable (FrameOutput) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body(self)) }
        }
    }

    func latest() async throws -> UInt64 {
        let (time, error) = await queued { ($0.latestTime, $0.failure) }
        if let error { throw error }
        return time
    }

    func refresh(after time: UInt64) async {
        await queued { output in
            output.selector.requireFresh(after: time)
            guard let channel = output.channel, output.latestTime != 0 else { return }
            // Finishing a stream still lets its iterator drain the buffered JPEG.
            channel.continuation.finish()
            output.channel = Frames.makeStream(bufferingPolicy: .bufferingNewest(1))
            output.waitID = nil
            output.latestTime = 0
        }
    }

    func next(after time: UInt64, timeout: DispatchTimeInterval = .seconds(5)) async throws -> LiveFrame {
        try Task.checkCancellation()
        let id = UUID()
        let (stream, error) = await queued { output -> (Frames?, AgentError?) in
            guard let channel = output.channel, output.waitID == nil else { return (nil, output.failure) }
            output.waitID = id
            output.queue.asyncAfter(deadline: .now() + timeout) { [weak output] in
                guard let output, output.waitID == id, output.latestTime <= time else { return }
                output.close(error: .frameTimeout)
            }
            return (channel.stream, nil)
        }
        guard let stream else { throw error ?? AgentError.captureFailed }
        for try await frame in stream where frame.capturedAt > time {
            let closed = await queued { output -> AgentError? in
                guard output.channel != nil, output.waitID == id else { return output.failure ?? .captureFailed }
                output.waitID = nil
                return nil
            }
            if let closed { throw closed }
            try Task.checkCancellation()
            return frame
        }
        try Task.checkCancellation()
        throw AgentError.captureFailed
    }

    func finish() async {
        let notification = await queued { output in
            output.close()
            return output.failureNotification
        }
        await notification?.value
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        didStopWithError(error)
    }

    func didStopWithError(_ error: Error) {
        let reason = AgentError.capture(error)
        queue.async { self.close(error: reason) }
    }

    private func close(error: AgentError? = nil) {
        guard let channel else { return }
        self.channel = nil
        failure = error ?? .captureFailed
        waitID = nil
        latestTime = 0
        selector = FrameSelector(threshold: options.threshold)
        channel.continuation.finish(throwing: error)
        if let error {
            failureNotification = Task { @MainActor [onFailure] in onFailure(error) }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, channel != nil, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let time = info[.displayTime] as? UInt64, let buffer = sampleBuffer.imageBuffer else { return }
        do { try process(buffer, at: time, dirtyRects: info[.dirtyRects]) }
        catch { close(error: .captureFailed) }
    }

    static func dirtyHint(_ rects: Any?, size: FrameSize) -> CGPoint? {
        guard let raw = (rects as? [Any])?.first else { return nil }
        let rect: CGRect?
        if let dictionary = raw as? NSDictionary {
            rect = CGRect(dictionaryRepresentation: dictionary)
        } else {
            rect = raw as? CGRect
        }
        guard let rect, !rect.isEmpty else { return nil }
        return CGPoint(x: rect.midX / CGFloat(size.width), y: rect.midY / CGFloat(size.height))
    }

    func process(_ buffer: CVPixelBuffer, at time: UInt64, dirtyRects: Any? = nil) throws {
        let size = FrameSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let luma = try Self.grid(buffer)
        guard selector.select(luma, at: time, hint: Self.dirtyHint(dirtyRects, size: size)) else { return }
        let selected = mach_absolute_time()
        let image = CIImage(cvPixelBuffer: buffer)
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                                    options: [quality: options.jpegQuality])
        else { throw AgentError.captureFailed }
        let encoded = mach_absolute_time()
        let frame = LiveFrame(jpeg: jpeg, size: size, capturedAt: time,
                              selectionMS: Self.ms(time, selected), encodeMS: Self.ms(selected, encoded))
        latestTime = time
        channel?.continuation.yield(frame)
    }

    private static func ms(_ start: UInt64, _ end: UInt64) -> Double {
        CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(end - min(start, end))) * 1000
    }

    static func grid(_ buffer: CVPixelBuffer) throws -> [UInt8] {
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
