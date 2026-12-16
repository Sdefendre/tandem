import Accelerate
import AVFoundation

/// Measure microphone time, not gaps between recognition callbacks. A slow
/// recognition service must not turn a mid-sentence pause in updates into Run.
struct SpeechEndpoint {
    private var quietDuration: TimeInterval = 0
    private var peak: Float = 0
    private var floor: Float = .infinity
    private var hasTranscript = false
    private var ended = false

    mutating func receivedTranscript() {
        hasTranscript = true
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
        } else {
            quietDuration += duration
        }
        guard hasTranscript, quietDuration >= 0.7 else { return false }
        ended = true
        return true
    }
}
