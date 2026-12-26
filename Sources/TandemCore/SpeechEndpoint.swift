import Accelerate
import AVFoundation

/// Measure microphone time, not gaps between recognition callbacks. A slow
/// recognition service must not turn a mid-sentence pause in updates into Run.
package struct SpeechEndpoint {
    private static let fallback = 0.7

    private var quietDuration: TimeInterval = 0
    private var peak: Float = 0
    private var floor: Float = .infinity
    private let window: TimeInterval
    private var hasTranscript = false
    private var incomplete = false
    private var ended = false

    init(silenceMilliseconds: Int = 400) {
        window = Double(min(700, max(350, silenceMilliseconds))) / 1000
    }

    mutating func receivedTranscript(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { hasTranscript = true }
        incomplete = words.isEmpty || Self.needsContinuation(words)
    }

    package static func needsContinuation(_ text: String) -> Bool {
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
            return false
        }
        quietDuration += duration
        guard hasTranscript, quietDuration >= (incomplete ? Self.fallback : window) else { return false }
        ended = true
        return true
    }
}
