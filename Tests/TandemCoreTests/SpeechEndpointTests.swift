import AVFoundation
import Testing
@testable import TandemCore

struct SpeechEndpointTests {
    private func feed(_ endpoint: inout SpeechEndpoint, frames: Int, rms: Float) -> [Int] {
        var boundaries = [Int]()
        for frame in 1...frames where endpoint.append(rms: rms, duration: 0.02) {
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
        var end = SpeechEndpoint()
        end.receivedTranscript()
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
        endpoint.receivedTranscript()
        for i in 0..<960 { channels[0][i] = 0; channels[1][i] = 0.06 }
        for _ in 0..<60 {
            let ended = endpoint.append(buffer)
            #expect(!ended)
        }
        for i in 0..<960 { channels[1][i] = 0.008 }
        var boundaries = [Int]()
        for frame in 1...80 where endpoint.append(buffer) { boundaries.append(frame) }
        #expect(boundaries == [35])
    }
}
