import AVFoundation
import Foundation
import Speech

public enum SpeechError: LocalizedError, Sendable, Equatable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case recognizerUnavailable
    case audioInputUnavailable

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            "Microphone access is required for speech input."
        case .speechPermissionDenied:
            "Speech recognition permission is required for speech input."
        case .recognizerUnavailable:
            "Speech recognizer is currently unavailable."
        case .audioInputUnavailable:
            "No usable microphone audio input is available."
        }
    }
}

@MainActor
public protocol SpeechTranscriber: AnyObject {
    var onFinish: (@MainActor (String) -> Void)? { get set }
    func start(
        onText: @escaping @MainActor @Sendable (String) -> Void,
        onError: @escaping @MainActor @Sendable (String) -> Void
    ) async throws
    func stop()
}

@MainActor
public final class AppleSpeechTranscriber: SpeechTranscriber {
    public var onFinish: (@MainActor (String) -> Void)?
    private let endOnSilence: Bool
    private var finalTimeout: Task<Void, Never>?
    private let session = SessionBox()
    private var sessionID: UInt64 = 0

    public init(endOnSilence: Bool = false) {
        self.endOnSilence = endOnSilence
    }

    deinit {
        session.clear()
    }

    public func start(
        onText: @escaping @MainActor @Sendable (String) -> Void,
        onError: @escaping @MainActor @Sendable (String) -> Void
    ) async throws {
        stop()
        let id = sessionID

        guard await Self.requestMicrophoneAuthorization() else {
            try Task.checkCancellation()
            guard sessionID == id else { return }
            throw SpeechError.microphonePermissionDenied
        }
        try Task.checkCancellation()
        guard sessionID == id else { return }

        guard await Self.requestSpeechAuthorization() == .authorized else {
            try Task.checkCancellation()
            guard sessionID == id else { return }
            throw SpeechError.speechPermissionDenied
        }
        try Task.checkCancellation()
        guard sessionID == id else { return }

        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            throw SpeechError.recognizerUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechError.audioInputUnavailable
        }

        let bridge = AudioTapBridge(request: request, endOnSilence: endOnSilence) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id else { return }
                // Never run a stale partial if recognition stalls after endAudio.
                self.finalTimeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    guard let self, self.sessionID == id else { return }
                    self.stop()
                    onError("Speech recognition did not finish. Check the draft before running it.")
                }
            }
        }
        Self.installTap(on: inputNode, format: format, bridge: bridge)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            bridge.finish()
            throw error
        }

        let task = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errorMessage in
            guard let self else { return }
            Task { @MainActor in
                if self.sessionID == id, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    bridge.receivedTranscript()
                }
                self.handleEvent(
                    sessionID: id,
                    text: text,
                    isFinal: isFinal,
                    errorMessage: errorMessage,
                    onText: onText,
                    onError: onError
                )
            }
        }

        session.store(engine: engine, bridge: bridge, recognizer: recognizer, task: task)
    }

    public func stop() {
        sessionID &+= 1
        finalTimeout?.cancel()
        finalTimeout = nil
        session.clear()
    }

    private func handleEvent(
        sessionID id: UInt64,
        text: String?,
        isFinal: Bool,
        errorMessage: String?,
        onText: @MainActor (String) -> Void,
        onError: @MainActor (String) -> Void
    ) {
        guard sessionID == id else { return }

        if let text, !text.isEmpty {
            onText(text)
        }
        guard sessionID == id else { return }

        if let errorMessage {
            stop()
            onError(errorMessage)
        } else if isFinal {
            stop()
            onFinish?(text ?? "")
        }
    }

    private nonisolated static func requestMicrophoneAuthorization() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { result in
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func installTap(
        on node: AVAudioInputNode,
        format: AVAudioFormat,
        bridge: AudioTapBridge
    ) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            bridge.append(buffer)
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onEvent(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                error?.localizedDescription
            )
        }
    }
}

private final class AudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    private let endOnSilence: Bool
    private let onEndpoint: @Sendable () -> Void
    private var endpoint = SpeechEndpoint()

    init(request: SFSpeechAudioBufferRecognitionRequest, endOnSilence: Bool,
         onEndpoint: @escaping @Sendable () -> Void) {
        self.request = request
        self.endOnSilence = endOnSilence
        self.onEndpoint = onEndpoint
    }

    func receivedTranscript() {
        lock.withLock { endpoint.receivedTranscript() }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let completed = lock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in
            guard let request else { return nil }
            request.append(buffer)
            guard endOnSilence, endpoint.append(buffer) else { return nil }
            self.request = nil
            return request
        }
        if let completed {
            completed.endAudio()
            onEndpoint()
        }
    }

    func finish() {
        lock.withLock {
            let current = request
            request = nil
            current?.endAudio()
        }
    }
}

private final class SessionBox: @unchecked Sendable {
    private struct Active {
        let engine: AVAudioEngine
        let bridge: AudioTapBridge
        let recognizer: SFSpeechRecognizer
        let task: SFSpeechRecognitionTask
    }

    private let lock = NSLock()
    private var active: Active?

    func store(
        engine: AVAudioEngine,
        bridge: AudioTapBridge,
        recognizer: SFSpeechRecognizer,
        task: SFSpeechRecognitionTask
    ) {
        let previous: Active? = lock.withLock {
            let old = active
            active = Active(engine: engine, bridge: bridge, recognizer: recognizer, task: task)
            return old
        }
        Self.teardown(previous)
    }

    func clear() {
        let previous: Active? = lock.withLock {
            let old = active
            active = nil
            return old
        }
        Self.teardown(previous)
    }

    private static func teardown(_ session: Active?) {
        guard let session else { return }
        session.engine.inputNode.removeTap(onBus: 0)
        session.engine.stop()
        session.bridge.finish()
        session.task.cancel()
    }
}
