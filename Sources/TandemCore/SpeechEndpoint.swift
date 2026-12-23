import Accelerate
import AVFoundation

/// Measure microphone time, not gaps between recognition callbacks. A slow
/// recognition service must not turn a mid-sentence pause in updates into Run.
struct SpeechEndpoint {
    private static let fallback = 0.7
    private static let stabilization = 0.18

    private var quietDuration: TimeInterval = 0
    private var peak: Float = 0
    private var floor: Float = .infinity
    private let window: TimeInterval
    private var hasTranscript = false
    private var transcript = ""
    private var incomplete = false
    /// Position of the last text change within this pause, in audio seconds.
    private var revisedAt: TimeInterval = 0
    private(set) var earlyTranscript: String?
    private var ended = false

    init(silenceMilliseconds: Int = UserDefaults.standard.integer(forKey: "SpeechSilenceMilliseconds")) {
        window = (350...700).contains(silenceMilliseconds) ? Double(silenceMilliseconds) / 1000 : 0.4
    }

    mutating func receivedTranscript(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != transcript else { return }
        if !words.isEmpty { hasTranscript = true }
        transcript = words
        revisedAt = quietDuration
        earlyTranscript = nil
        incomplete = words.isEmpty || Self.needsContinuation(words)
    }

    private static func needsContinuation(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        if ",:;–—-…".contains(last) || text.hasSuffix("...") { return true }
        let word = text.split(whereSeparator: { $0.isWhitespace }).last?.lowercased()
            .trimmingCharacters(in: .punctuationCharacters)
        switch word {
        case "and", "or", "but", "so", "um", "uh", "the", "to", "a", "an", "with", "for", "of", "in":
            return true
        default:
            return false
        }
    }

    mutating func append(_ buffer: AVAudioPCMBuffer) -> Bool {
        let format = buffer.format
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0,
              format.sampleRate > 0 else { return false }
        var level: Float = 0
        for index in 0..<Int(format.channelCount) {
            var rms: Float = 0
            vDSP_rmsqv(channels[index], vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            level = max(level, rms)
        }
        return append(rms: level, duration: Double(buffer.frameLength) / format.sampleRate)
    }

    mutating func append(rms: Float, duration: TimeInterval) -> Bool {
        guard !ended, duration > 0, duration.isFinite, rms.isFinite else { return false }
        // Decay an isolated loud peak so it cannot mask a quieter continuation.
        peak = max(rms, peak * Float(pow(0.5, duration / 1.5)))
        floor = min(rms, floor + Float(duration) * 0.001)
        let background = min(peak * 0.4, floor * 1.8)
        let threshold = min(0.025, max(0.0015, peak * 0.08, background))
        if rms >= threshold {
            quietDuration = 0
            revisedAt = 0
            earlyTranscript = nil
            return false
        }
        quietDuration += duration
        guard hasTranscript else { return false }

        // Only speculate on new words received during this stretch of quiet.
        // A pre-pause prefix cannot become fresh just by waiting longer.
        if window < Self.fallback, !incomplete, revisedAt > 0, quietDuration >= Self.stabilization {
            earlyTranscript = transcript
        }
        if quietDuration < Self.fallback {
            guard quietDuration >= window, !incomplete, quietDuration - revisedAt >= Self.stabilization else { return false }
        } else {
            // Even continuous revisions must eventually flush to Apple's final.
            earlyTranscript = nil
        }
        ended = true
        return true
    }
}
