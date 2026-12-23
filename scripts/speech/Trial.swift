// Compiled in the same file as each revision's Speech.swift to exercise its
// private bridge and recognition callback without changing app access control.
private extension AppleSpeechTranscriber {
    static func startTrial(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        bridge: AudioTapBridge,
        onEvent: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        #if BASELINE
        startRecognitionTask(recognizer: recognizer, request: request, onEvent: onEvent)
        #else
        startRecognitionTask(recognizer: recognizer, request: request, bridge: bridge, onEvent: onEvent)
        #endif
    }
}

@main @MainActor
private final class Trial {
    private let file: AVAudioFile
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))!
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private var bridge: AudioTapBridge!
    private var start = 0.0
    private var endpoint: Double?
    private var lastChange: Double?
    private var lastPartial = ""
    private var finished = false

    private init() throws {
        file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
    }

    static func main() throws {
        let trial = try Trial()
        try trial.run()
    }

    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - start }

    private func run() throws {
        precondition(recognizer.isAvailable && recognizer.supportsOnDeviceRecognition)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        let onEndpoint: @Sendable () -> Void = {
            MainActor.assumeIsolated { self.endpoint = self.elapsed }
        }
        #if BASELINE
        bridge = AudioTapBridge(request: request, endOnSilence: true, onEndpoint: onEndpoint)
        #else
        // Inject the app's unset on-device default, independent of host preferences.
        let detector = AppleSpeechTranscriber.speechEndpoint(onDevice: true, setting: nil)
        bridge = AudioTapBridge(request: request, endOnSilence: true, endpoint: detector, onEndpoint: onEndpoint)
        #endif
        task = AppleSpeechTranscriber.startTrial(
            recognizer: recognizer, request: request, bridge: bridge
        ) { text, isFinal, error in
            Task { @MainActor in
                guard !self.finished else { return }
                if let error { fatalError(error) }
                guard let text else { return }
                if isFinal { self.finish(text); return }
                #if BASELINE
                // Main forwards partials after the actor hop. The new production
                // callback already delivered the cue on its recognition queue.
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.bridge.receivedTranscript()
                }
                #endif
                if text != self.lastPartial {
                    self.lastChange = self.elapsed
                    self.lastPartial = text
                }
            }
        }

        // Deliver complete 20 ms mic buffers against absolute deadlines.
        start = ProcessInfo.processInfo.systemUptime
        while file.framePosition < file.length && endpoint == nil && !finished {
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 320)!
            try file.read(into: buffer, frameCount: 320)
            let deadline = Double(file.framePosition) / file.processingFormat.sampleRate
            RunLoop.main.run(until: Date(timeIntervalSinceNow: max(0, deadline - elapsed)))
            if !finished { bridge.append(buffer) }
        }
        while !finished, let endpoint, elapsed < endpoint + 3 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard finished else { fatalError("No endpoint or transcript within timeout") }
        task?.cancel()
        bridge = nil
    }

    private func finish(_ text: String) {
        guard !finished else { return }
        let finish = elapsed
        finished = true
        let result: [String: Any] = [
            "endpoint": endpoint as Any, "finish": finish, "source": "apple", "text": text,
            "lastChange": lastChange as Any, "partial": lastPartial
        ]
        print(String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    }
}
