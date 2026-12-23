// Compiled in the same file as each revision's Speech.swift to exercise its
// private AudioTapBridge without changing access control in the app.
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
        #if BASELINE
        bridge = AudioTapBridge(request: request, endOnSilence: true) {
            MainActor.assumeIsolated { self.endpoint = self.elapsed }
        }
        #else
        bridge = AudioTapBridge(request: request, endOnSilence: true) { bridge in
            MainActor.assumeIsolated { self.endpoint = self.elapsed }
            Task { @MainActor in
                if let early = bridge.earlyTranscript { self.finish(early, source: "partial") }
            }
        }
        #endif
        recognizer.queue = .main
        task = recognizer.recognitionTask(with: request) { result, error in
            guard !self.finished else { return }
            if let error { fatalError(error.localizedDescription) }
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            if result.isFinal { self.finish(text, source: "apple"); return }
            if text != self.lastPartial {
                self.lastChange = self.elapsed
                self.lastPartial = text
            }
            #if BASELINE
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.bridge.receivedTranscript()
            }
            #else
            self.bridge.receivedTranscript(text)
            #endif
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

    private func finish(_ text: String, source: String) {
        guard !finished else { return }
        let finish = elapsed
        finished = true
        let result: [String: Any] = [
            "endpoint": endpoint as Any, "finish": finish, "source": source, "text": text,
            "lastChange": lastChange as Any, "partial": lastPartial
        ]
        print(String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    }
}
