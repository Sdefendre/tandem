import AVFoundation
import Testing
@testable import TandemCore

struct SpeechEndpointTests {
    private func feed(_ endpoint: inout SpeechEndpoint, frames: Int, rms: Float) -> [Int] {
        var boundaries = [Int]()
        for frame in 1...frames where endpoint.append(rms: rms, duration: 0.02) == .commit {
            boundaries.append(frame)
        }
        return boundaries
    }

    @Test func silenceAloneNeverRunsAnything() {
        var end = SpeechEndpoint()
        #expect(feed(&end, frames: 200, rms: 0).isEmpty)
        #expect(feed(&end, frames: 5, rms: 0.06).isEmpty)
        #expect(feed(&end, frames: 60, rms: 0).isEmpty)
    }

    @Test func realAudioActivityResetsPauseDespiteNoTranscriptChanges() {
        var end = SpeechEndpoint(configuration: .legacy)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 100, rms: 0.08).isEmpty)
        #expect(feed(&end, frames: 30, rms: 0.001).isEmpty)
        #expect(feed(&end, frames: 4, rms: 0.025).isEmpty)
        #expect(feed(&end, frames: 100, rms: 0.0005) == [35])
    }

    @Test func backgroundNoiseAndRealPCM() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        buffer.frameLength = 960
        let channels = try #require(buffer.floatChannelData)
        var endpoint = SpeechEndpoint()
        endpoint.receivedTranscript("Open Calendar")
        for i in 0..<960 { channels[0][i] = 0; channels[1][i] = 0.06 }
        for _ in 0..<60 {
            let event = endpoint.append(buffer)
            #expect(event != .commit)
        }
        for i in 0..<960 { channels[1][i] = 0.008 }
        var boundaries = [Int]()
        for frame in 1...80 where endpoint.append(buffer) == .commit { boundaries.append(frame) }
        #expect(boundaries == [20])
    }

    /// Run on generated speech with one second of appended digital silence.
    /// The transcript signal is simulated. No microphone or Speech permission is needed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_AUDIO_FIXTURE"] != nil))
    func spokenRequestHasExactlyOneEndpointAfterSpeech() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANDEM_AUDIO_FIXTURE"])
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        let count = AVAudioFrameCount(format.sampleRate * 0.02)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        var endpoint = SpeechEndpoint()
        var elapsed: Double = 0
        var lastSound: Double = 0
        var boundaries = [Double]()
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: count)
            try #require(buffer.frameLength > 0)
            elapsed += Double(buffer.frameLength) / format.sampleRate
            let samples = try #require(buffer.floatChannelData)
            for channel in 0..<Int(format.channelCount) {
                let values = UnsafeBufferPointer(start: samples[channel], count: Int(buffer.frameLength))
                if values.contains(where: { abs($0) > 0.01 }) {
                    endpoint.receivedTranscript("Can you please open my calculator?")
                    lastSound = elapsed
                }
            }
            if endpoint.append(buffer) == .commit { boundaries.append(elapsed) }
        }
        buffer.frameLength = count
        let samples = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            samples[channel].update(repeating: 0, count: Int(count))
        }
        for _ in 0..<50 {
            elapsed += Double(count) / format.sampleRate
            if endpoint.append(buffer) == .commit { boundaries.append(elapsed) }
        }
        #expect(lastSound > 0)
        #expect(boundaries.count == 1)
        let delay = try #require(boundaries.first) - lastSound
        print("Endpoint after last audible fixture block", delay, "seconds")
        #expect((0.35...0.50).contains(delay))
    }
}
