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

    @Test func defaultAndConfiguredSilenceWindows() {
        for (milliseconds, frame) in [(0, 20), (350, 18), (450, 23), (600, 30), (-1, 20), (701, 20)] {
            var end = SpeechEndpoint(silenceMilliseconds: milliseconds)
            end.receivedTranscript("Show tomorrow")
            #expect(feed(&end, frames: 50, rms: 0) == [frame])
            #expect(end.earlyTranscript == nil)
        }
    }

    @Test func fallbackAlwaysWaitsForAppleFinal() {
        var end = SpeechEndpoint(silenceMilliseconds: 700)
        #expect(feed(&end, frames: 5, rms: 0).isEmpty)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 29, rms: 0).isEmpty)
        #expect(end.earlyTranscript == nil)
        #expect(feed(&end, frames: 5, rms: 0) == [1])
        #expect(end.earlyTranscript == nil)
    }

    @Test func incompleteClauseKeepsListeningAcrossHalfSecondPause() {
        for tail in ["AND.", "or", "but", "so", "um", "Uh", "the", "to", "Monday,", "next…", "next..."] {
            var end = SpeechEndpoint()
            end.receivedTranscript("Show me " + tail)
            #expect(feed(&end, frames: 25, rms: 0).isEmpty)
            #expect(end.earlyTranscript == nil)
            #expect(feed(&end, frames: 5, rms: 0.08).isEmpty)
            end.receivedTranscript("Show me tomorrow")
            #expect(feed(&end, frames: 40, rms: 0) == [20])
        }
    }

    @Test func incompleteAndChangingPartialsAreBounded() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open the")
        #expect(feed(&end, frames: 30, rms: 0).isEmpty)
        end.receivedTranscript("Open the calendar")
        #expect(feed(&end, frames: 10, rms: 0) == [5])
        #expect(end.earlyTranscript == nil)
    }

    @Test func revisionReplacesCandidateAndExtendsQuietWindow() {
        var end = SpeechEndpoint()
        #expect(feed(&end, frames: 5, rms: 0).isEmpty)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 12, rms: 0).isEmpty)
        #expect(end.earlyTranscript == "Open Calendar")
        end.receivedTranscript("Open Calculator")
        #expect(end.earlyTranscript == nil)
        #expect(feed(&end, frames: 6, rms: 0).isEmpty)
        end.receivedTranscript(" Open Calculator ")
        #expect(feed(&end, frames: 10, rms: 0) == [3])
        #expect(end.earlyTranscript == "Open Calculator")
        // A revision queued ahead of the main-actor commit must also invalidate it.
        end.receivedTranscript("Open Calculator instead")
        #expect(end.earlyTranscript == nil)
    }

    @Test func withdrawnPartialCannotBeCommitted() {
        var end = SpeechEndpoint()
        #expect(feed(&end, frames: 5, rms: 0).isEmpty)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 10, rms: 0).isEmpty)
        #expect(end.earlyTranscript != nil)
        end.receivedTranscript("  ")
        // Still close the request at the fallback so Apple can finalize it.
        #expect(feed(&end, frames: 30, rms: 0) == [20])
        #expect(end.earlyTranscript == nil)
    }

    @Test func resumedSpeechDiscardsCandidateEvenIfOldTextRepeats() {
        var end = SpeechEndpoint()
        #expect(feed(&end, frames: 5, rms: 0).isEmpty)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 10, rms: 0).isEmpty)
        #expect(end.earlyTranscript == "Open Calendar")
        #expect(feed(&end, frames: 2, rms: 0.08).isEmpty)
        #expect(end.earlyTranscript == nil)
        #expect(feed(&end, frames: 5, rms: 0).isEmpty)
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 30, rms: 0) == [15])
        #expect(end.earlyTranscript == nil)
    }

    @Test func realAudioActivityResetsPauseDespiteNoTranscriptChanges() {
        var end = SpeechEndpoint(silenceMilliseconds: 700)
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
        endpoint.receivedTranscript("Spoken request")
        for i in 0..<960 { channels[0][i] = 0; channels[1][i] = 0.06 }
        for _ in 0..<60 {
            let ended = endpoint.append(buffer)
            #expect(!ended)
        }
        for i in 0..<960 { channels[1][i] = 0.008 }
        var boundaries = [Int]()
        for frame in 1...80 where endpoint.append(buffer) { boundaries.append(frame) }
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
                    endpoint.receivedTranscript("Spoken request")
                    lastSound = elapsed
                }
            }
            if endpoint.append(buffer) { boundaries.append(elapsed) }
        }
        buffer.frameLength = count
        let samples = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            samples[channel].update(repeating: 0, count: Int(count))
        }
        for _ in 0..<50 {
            elapsed += Double(count) / format.sampleRate
            if endpoint.append(buffer) { boundaries.append(elapsed) }
        }
        #expect(lastSound > 0)
        #expect(boundaries.count == 1)
        let delay = try #require(boundaries.first) - lastSound
        print("Endpoint after last audible fixture block", delay, "seconds")
        #expect((0.30...0.50).contains(delay))
    }
}
