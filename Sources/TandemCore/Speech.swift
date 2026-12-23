import AVFoundation
import Foundation
import Speech

public enum SpeechError: LocalizedError, Sendable, Equatable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case recognizerUnavailable
    case audioInputUnavailable
    case onDeviceUnavailable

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
        case .onDeviceUnavailable:
            "Spoken corrections need on-device speech recognition, which isn't available. Nothing was recorded."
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
    /// Screen preloading is only eligible for a request actually configured for local speech.
    package var onDeviceStart: (@MainActor () -> Void)?
    private let endOnSilence: Bool
    private let endpointConfiguration: SpeechEndpoint.Configuration
    /// Never fall back to Apple's speech servers. Corrections during a run require this.
    public let requiresOnDevice: Bool
    private var finalTimeout: Task<Void, Never>?
    private var turn = SpeechTurnGate()
    private let session = SessionBox()
    private var sessionID: UInt64 = 0

    public init(
        endOnSilence: Bool = false,
        requiresOnDevice: Bool = false,
        silenceMilliseconds: Int = 400
    ) {
        self.endOnSilence = endOnSilence
        self.requiresOnDevice = requiresOnDevice
        endpointConfiguration = .milliseconds(silenceMilliseconds)
    }

    /// Whether to require on-device recognition. Throws before any audio is captured
    /// when it is required but unsupported.
    static func onDevice(supported: Bool, required: Bool) throws -> Bool {
        guard supported || !required else { throw SpeechError.onDeviceUnavailable }
        return supported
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

        let onDevice = try Self.onDevice(supported: recognizer.supportsOnDeviceRecognition, required: requiresOnDevice)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDevice

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechError.audioInputUnavailable
        }

        turn = SpeechTurnGate()
        let bridge = AudioTapBridge(
            request: request,
            endOnSilence: endOnSilence,
            configuration: endpointConfiguration,
            onPrepare: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == id else { return }
                    // Snapshot the latest partial while the silence window is still counting.
                    // Apple's endAudio() cannot be undone, so the request stays open until commit.
                    _ = self.turn.handle(.prepareFinal)
                }
            },
            onResume: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == id else { return }
                    _ = self.turn.handle(.speechResumed)
                }
            }
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id else { return }
                _ = self.turn.handle(.commit)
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
                    bridge.receivedTranscript(text)
                    self.turn.receivedPartial(text)
                    if isFinal { self.turn.receivedFinal(text) }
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
        if onDevice { onDeviceStart?() }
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
    private let onPrepare: @Sendable () -> Void
    private let onResume: @Sendable () -> Void
    private let onEndpoint: @Sendable () -> Void
    private var endpoint: SpeechEndpoint

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        endOnSilence: Bool,
        configuration: SpeechEndpoint.Configuration,
        onPrepare: @escaping @Sendable () -> Void,
        onResume: @escaping @Sendable () -> Void,
        onEndpoint: @escaping @Sendable () -> Void
    ) {
        self.request = request
        self.endOnSilence = endOnSilence
        self.onPrepare = onPrepare
        self.onResume = onResume
        self.onEndpoint = onEndpoint
        endpoint = SpeechEndpoint(configuration: configuration)
    }

    func receivedTranscript(_ text: String) {
        lock.withLock { endpoint.receivedTranscript(text) }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let action = lock.withLock { () -> (SpeechEndpoint.Event, SFSpeechAudioBufferRecognitionRequest?) in
            guard let request else { return (.none, nil) }
            request.append(buffer)
            guard endOnSilence else { return (.none, nil) }
            let event = endpoint.append(buffer)
            guard event == .commit else { return (event, nil) }
            self.request = nil
            return (event, request)
        }
        switch action.0 {
        case .none:
            break
        case .prepareFinal:
            onPrepare()
        case .speechResumed:
            onResume()
        case .commit:
            if let completed = action.1 {
                completed.endAudio()
                onEndpoint()
            }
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
