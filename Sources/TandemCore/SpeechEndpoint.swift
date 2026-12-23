import Accelerate
import AVFoundation

/// Measure microphone time, not gaps between recognition callbacks. A slow
/// recognition service must not turn a mid-sentence pause in updates into Run.
struct SpeechEndpoint {
    enum Event: Equatable {
        case none
        /// Silence has lasted long enough to snapshot a candidate final transcript.
        case prepareFinal
        /// Speech resumed after a prepare. Discard the candidate and keep listening.
        case speechResumed
        /// The silence window closed. End the recognition request.
        case commit
    }

    struct Configuration: Equatable, Sendable {
        var silenceWindow: TimeInterval
        var prepareAfter: TimeInterval
        var unfinishedSilenceWindow: TimeInterval

        static let defaultSilenceMilliseconds = 400
        static let legacySilenceMilliseconds = 700

        static let `default` = Configuration.milliseconds(defaultSilenceMilliseconds)
        static let legacy = Configuration.milliseconds(legacySilenceMilliseconds)

        static func milliseconds(_ milliseconds: Int) -> Configuration {
            let clamped = min(2_000, max(250, milliseconds))
            let window = TimeInterval(clamped) / 1_000
            return Configuration(
                silenceWindow: window,
                prepareAfter: min(0.18, window * 0.4),
                unfinishedSilenceWindow: max(window, TimeInterval(legacySilenceMilliseconds) / 1_000)
            )
        }
    }

    private let configuration: Configuration
    private var quietDuration: TimeInterval = 0
    private var peak: Float = 0
    private var floor: Float = .infinity
    private var hasTranscript = false
    private var transcript = ""
    private var prepared = false
    private var ended = false

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    mutating func receivedTranscript(_ text: String = "") {
        hasTranscript = true
        if !text.isEmpty { transcript = text }
    }

    mutating func append(_ buffer: AVAudioPCMBuffer) -> Event {
        let format = buffer.format
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0,
              format.sampleRate > 0 else { return .none }
        var level: Float = 0
        for index in 0..<Int(format.channelCount) {
            var rms: Float = 0
            vDSP_rmsqv(channels[index], vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            level = max(level, rms)
        }
        return append(rms: level, duration: Double(buffer.frameLength) / format.sampleRate)
    }

    mutating func append(rms: Float, duration: TimeInterval) -> Event {
        guard !ended, duration > 0, duration.isFinite, rms.isFinite else { return .none }
        // Decay an isolated loud peak so it cannot mask a quieter continuation.
        peak = max(rms, peak * Float(pow(0.5, duration / 1.5)))
        floor = min(rms, floor + Float(duration) * 0.001)
        let background = min(peak * 0.4, floor * 1.8)
        let threshold = min(0.025, max(0.0015, peak * 0.08, background))
        if rms >= threshold {
            quietDuration = 0
            if prepared {
                prepared = false
                return .speechResumed
            }
            return .none
        }
        quietDuration += duration
        guard hasTranscript else { return .none }
        if !prepared, quietDuration + 1e-9 >= configuration.prepareAfter {
            prepared = true
            return .prepareFinal
        }
        let window = SpeechPhrase.looksUnfinished(transcript)
            ? configuration.unfinishedSilenceWindow
            : configuration.silenceWindow
        guard prepared, quietDuration + 1e-9 >= window else { return .none }
        ended = true
        return .commit
    }
}

/// Hold a candidate final while the silence window is still counting.
struct SpeechTurnGate {
    enum Outcome: Equatable {
        case none
        case prepareFinal
        case discardPrepared
        case commit(String)
    }

    private(set) var partial = ""
    private(set) var preparedFinal: String?
    private(set) var heldFinal: String?
    private(set) var committedTranscript: String?

    mutating func receivedPartial(_ text: String) {
        partial = text
    }

    mutating func receivedFinal(_ text: String) {
        heldFinal = text
    }

    mutating func handle(_ event: SpeechEndpoint.Event) -> Outcome {
        switch event {
        case .none:
            return .none
        case .prepareFinal:
            preparedFinal = partial
            heldFinal = nil
            return .prepareFinal
        case .speechResumed:
            preparedFinal = nil
            heldFinal = nil
            return .discardPrepared
        case .commit:
            let text = heldFinal ?? preparedFinal ?? partial
            committedTranscript = text
            return .commit(text)
        }
    }
}

/// Spoken commands often arrive without punctuation. Treat a trailing
/// conjunction, article, preposition, or bare command verb as mid-clause.
enum SpeechPhrase {
    private static let continuations: Set<String> = [
        "and", "or", "but", "so", "because", "if", "when", "while", "although",
        "then", "than", "to", "for", "with", "of", "in", "on", "at", "from", "by",
        "the", "a", "an", "my", "your", "our", "their",
        "open", "close", "click", "tap", "press", "type", "write", "show", "hide",
        "select", "choose", "find", "launch", "remind", "tell", "ask", "make", "set"
    ]

    static func looksUnfinished(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let last = trimmed.last, ",;:-—".contains(last) { return true }
        let lastWord = trimmed
            .split(whereSeparator: \.isWhitespace)
            .last
            .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() } ?? ""
        return continuations.contains(lastWord)
    }
}
