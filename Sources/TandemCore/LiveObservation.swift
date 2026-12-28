import AppKit
import CoreImage
@preconcurrency import ScreenCaptureKit

struct WindowTarget {
    let pid: pid_t
    let bounds: CGRect
    let title: String?
    var element: AXUIElement?

    func stillMatches(_ current: WindowTarget?) -> Bool {
        guard let current, current.pid == pid, current.bounds == bounds,
              let element, let focused = current.element else { return false }
        return CFEqual(element, focused)
    }

    func uniqueMatch(in candidates: [WindowTarget]) throws -> Int {
        guard pid != ProcessInfo.processInfo.processIdentifier else { throw AgentError.windowChanged }
        let matches = candidates.indices.filter { i in
            let candidate = candidates[i]
            return candidate.pid == pid
                && abs(bounds.minX - candidate.bounds.minX) <= 1 && abs(bounds.minY - candidate.bounds.minY) <= 1
                && abs(bounds.width - candidate.bounds.width) <= 1 && abs(bounds.height - candidate.bounds.height) <= 1
        }
        if matches.count == 1 { return matches[0] }
        guard let title, !title.isEmpty, matches.allSatisfy({ candidates[$0].title?.isEmpty == false })
        else { throw AgentError.windowChanged }
        let titled = matches.filter { candidates[$0].title == title }
        guard titled.count == 1 else { throw AgentError.windowChanged }
        return titled[0]
    }
}

@MainActor
protocol LiveSource: AnyObject {
    var onFailure: CaptureFailure { get set }
    var active: Bool { get }
    func start() async throws
    func nextFrame() async throws -> LiveFrame?
    func validate() async throws
    func stop() async
}

extension LiveSource {
    func take(refresh: Bool) async throws -> LiveFrame? {
        if refresh {
            // An idle window may produce no complete frames until a new stream starts.
            try await validate()
            // A pending change can trigger a fresh masked capture without restarting.
            if let frame = try await nextFrame() { return frame }
            await stop()
            try await start()
        }
        return try await nextFrame()
    }

    func reviewedFrame(refresh: Bool, settings: Settings, executor: Executor,
                       onEvent: Trail, confirm: Approval) async throws -> LiveFrame? {
        let target = executor.context(for: .screenshot)
        guard settings.liveVision, settings.permits("screenshot"),
              let reason = Policy.reason(for: .screenshot, context: target) else { throw AgentError.invalidVision }
        let provider = try settings.provider()
        guard let frame = try await take(refresh: refresh) else {
            if refresh { throw AgentError.frameTimeout }
            return nil
        }
        try Task.checkCancellation()
        let details = "Live window of \(target), \(frame.size.width) × \(frame.size.height), \(frame.jpeg.count) JPEG bytes."
        let prompt = "\(reason)\n\(details)\nProvider \(provider.account)"
        if !refresh { onEvent(.call(.screenshot)) }
        onEvent(.confirmation(.screenshot, prompt))
        guard await confirm(.screenshot, prompt, nil) else { throw AgentError.declined }
        try Task.checkCancellation()
        guard target == executor.context(for: .screenshot) else { throw AgentError.windowChanged }
        try await validate()
        onEvent(.result("screenshot", status: .ok))
        return frame
    }
}

@MainActor
final class LiveObservation: LiveSource {
    private let executor: MacExecutor
    private let options: LiveVisionOptions
    private var pinned: (target: WindowTarget, id: CGWindowID)?
    private var session: (target: WindowTarget, stream: SCStream, output: FrameOutput,
                          filter: SCContentFilter, config: SCStreamConfiguration)?
    private var lastTaken: UInt64 = 0
    var onFailure: CaptureFailure = { _ in }
    var active: Bool { session != nil }

    init(executor: MacExecutor, options: LiveVisionOptions) {
        self.executor = executor
        self.options = options
    }

    func start() async throws {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw AgentError.recordingDenied }
        guard let target = executor.inspectedWindow else { throw AgentError.windowChanged }
        if session != nil {
            try await validate()
            return
        }
        let requestedAt = mach_absolute_time()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let windows = content.windows.filter {
                $0.owningApplication?.processID == target.pid && $0.owningApplication?.bundleIdentifier != "com.sdefendre.Tandem"
            }
            let index = try target.uniqueMatch(in: windows.map {
                WindowTarget(pid: target.pid, bounds: $0.frame, title: $0.title)
            })
            let window = windows[index]
            if let pinned {
                guard pinned.id == window.windowID, pinned.target.stillMatches(target) else {
                    throw AgentError.windowChanged
                }
            } else {
                pinned = (target, window.windowID)
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = FrameSize(source: CGSize(width: target.bounds.width * scale, height: target.bounds.height * scale),
                                 maxEdge: options.maxEdge)
            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.scalesToFit = true
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
            config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(options.fps))
            config.showsCursor = false
            config.queueDepth = 3
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let output = FrameOutput(options: options, onFailure: onFailure)
            await output.refresh(after: requestedAt)
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            session = (target, stream, output, filter, config)
            try await validate()
            try await stream.startCapture()
            try await validate()
        } catch {
            await stop()
            try Task.checkCancellation()
            throw AgentError.capture(error)
        }
    }

    func validate() async throws {
        try Task.checkCancellation()
        guard let session else { throw AgentError.windowChanged }
        _ = try await session.output.latest()
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw AgentError.recordingDenied }
        guard session.target.stillMatches(executor.inspectedWindow) else { throw AgentError.windowChanged }
    }

    func nextFrame() async throws -> LiveFrame? {
        try await validate()
        guard let output = session?.output else { throw AgentError.windowChanged }
        guard let frame = try await output.nextSelected(after: lastTaken) else { return nil }
        try await validate()
        guard let session, let window = session.target.element else { throw AgentError.windowChanged }
        // The stream signals a change. Capture pixels between two reads of this same window.
        let reviewed = try await Self.freshFrame(window: session.target.bounds, quality: options.jpegQuality,
            selectionMS: frame.selectionMS, masks: {
                try await self.validate()
                let read = await AXReader.textBoxes(WindowReference(element: window), index: 0)
                guard !read.refused, let sensitive = await SecretRedactor.coverAsync(read.boxes) else {
                    throw AgentError.captureFailed
                }
                try await self.validate()
                return sensitive + read.fallbackFrames
            }, capture: {
                try await SCScreenshotManager.captureImage(contentFilter: session.filter,
                                                           configuration: session.config)
            })
        try await validate()
        lastTaken = frame.capturedAt
        return reviewed
    }

    private static let renderer = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    private static func smoothEdges(_ image: CGImage) -> CGImage? {
        // Sharp glyph edges can confuse local vision models at native resolution.
        // Keep the requested pixel grid and avoid sampling outside the window.
        let source = CIImage(cgImage: image)
        let smoothed = source.clampedToExtent().applyingGaussianBlur(sigma: 0.5)
        return renderer.createCGImage(smoothed, from: source.extent)
    }

    static func freshFrame(window: CGRect, quality: Double, selectionMS: Double,
                           masks: () async throws -> [CGRect], capture: () async throws -> CGImage) async throws -> LiveFrame {
        let captureStart = ContinuousClock.now
        let before = try await masks()
        try Task.checkCancellation()
        let image = try await capture()
        let captured = mach_absolute_time()
        let after = try await masks()
        try Task.checkCancellation()
        let start = ContinuousClock.now
        guard let rects = SecretRedactor.pixels(before + after, display: window,
                                                 width: image.width, height: image.height),
              // Mask before filtering so hidden pixels cannot bleed into visible
              // neighbors. Restore solid black inside every mask before encoding.
              let masked = SecretRedactor.blackout(image, rects),
              let smoothed = smoothEdges(masked),
              let result = SecretRedactor.blackout(smoothed, rects),
              let data = NSBitmapImageRep(cgImage: result)
                .representation(using: .jpeg, properties: [.compressionFactor: quality])
        else { throw AgentError.captureFailed }
        let captureTime = captureStart.duration(to: start).components
        let elapsed = start.duration(to: .now).components
        return LiveFrame(jpeg: data, size: FrameSize(width: image.width, height: image.height),
                         capturedAt: captured, selectionMS: selectionMS,
                         encodeMS: Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15,
                         freshCaptureMS: Double(captureTime.seconds) * 1000 + Double(captureTime.attoseconds) / 1e15)
    }

    func stop() async {
        guard let session else { return }
        self.session = nil
        lastTaken = 0
        await session.output.finish()
        try? await session.stream.stopCapture()
        try? session.stream.removeStreamOutput(session.output, type: .screen)
    }
}
