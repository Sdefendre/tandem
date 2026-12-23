import AVFoundation
import Foundation
import Speech
import Testing
@testable import TandemCore

/// Opt-in fixture benchmark. Generate audio with `scripts/benchmark-end-of-speech.sh`.
struct EndOfSpeechBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_EOS_BENCHMARK"] == "1"))
    func measureEndpointAndFakeFinalLatency() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["TANDEM_EOS_FIXTURES"])
        let fixtures = try loadFixtures(in: directory)
        #expect(!fixtures.isEmpty)

        print("Apple Speech authorization:", SFSpeechRecognizer.authorizationStatus().rawValue)
        print("Apple Speech available:", SFSpeechRecognizer()?.isAvailable ?? false)

        let runs = 10
        for mode in [BenchmarkMode.legacy, .shortWindow] {
            var endpointLatencies = [Double]()
            var fakeFinalLatencies = [Double]()
            var intact = [String: Bool]()
            for run in 1...runs {
                for fixture in fixtures {
                    let result = try replay(fixture, mode: mode)
                    if fixture.kind == .plain {
                        endpointLatencies.append(result.endpointDelay)
                        fakeFinalLatencies.append(result.fakeFinalDelay)
                    }
                    if run == 1 {
                        intact[fixture.name] = result.intact
                    } else {
                        intact[fixture.name] = (intact[fixture.name] ?? true) && result.intact
                    }
                }
            }
            print("MODE", mode.rawValue)
            print("  endpoint_ms", summarize(endpointLatencies.map { $0 * 1_000 }))
            print("  fake_final_ms", summarize(fakeFinalLatencies.map { $0 * 1_000 }))
            for name in intact.keys.sorted() {
                print("  intact", name, intact[name] == true ? "yes" : "no")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_EOS_APPLE_SPEECH"] == "1"))
    func measureAppleSpeechFinalLatencyIfAuthorized() async throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            print("Apple Speech is not authorized; live final-transcript latency was not measured.")
            return
        }
        let directory = try #require(ProcessInfo.processInfo.environment["TANDEM_EOS_FIXTURES"])
        let url = URL(fileURLWithPath: directory).appendingPathComponent("plain.wav")
        var latencies = [Double]()
        for _ in 1...10 {
            latencies.append(try await appleFinalLatency(url: url, window: 0.40))
        }
        print("apple_final_ms", summarize(latencies.map { $0 * 1_000 }))
    }
}

private enum BenchmarkMode: String {
    case legacy
    case shortWindow

    var configuration: SpeechEndpoint.Configuration {
        switch self {
        case .legacy: .legacy
        case .shortWindow: .default
        }
    }

    var earlyFinal: Bool {
        switch self {
        case .legacy: false
        case .shortWindow: true
        }
    }
}

private struct AudioFixture {
    enum Kind { case plain, pause }
    var name: String
    var url: URL
    var kind: Kind
    var expected: String
}

private struct ReplayResult {
    var endpointDelay: Double
    var fakeFinalDelay: Double
    var intact: Bool
}

private func loadFixtures(in directory: String) throws -> [AudioFixture] {
    let root = URL(fileURLWithPath: directory)
    let names: [(String, AudioFixture.Kind, String)] = [
        ("plain.wav", .plain, "Can you please open my calculator?"),
        ("pause300.wav", .pause, "Open Calendar and then open Mail"),
        ("pause500.wav", .pause, "Open Calendar and then open Mail"),
        ("conjunction.wav", .pause, "Open Calendar and then open Mail"),
        ("exact300.wav", .pause, "Open Calendar and then open Mail"),
        ("exact500.wav", .pause, "Open Calendar and then open Mail"),
        ("exact500-and.wav", .pause, "Open Calendar and then open Mail")
    ]
    return names.compactMap { name, kind, expected in
        let url = root.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return AudioFixture(name: name, url: url, kind: kind, expected: expected)
    }
}

private func replay(_ fixture: AudioFixture, mode: BenchmarkMode) throws -> ReplayResult {
    let file = try AVAudioFile(forReading: fixture.url)
    let format = file.processingFormat
    let count = AVAudioFrameCount(format.sampleRate * 0.02)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
    var endpoint = SpeechEndpoint(configuration: mode.configuration)
    var gate = SpeechTurnGate()
    var elapsed = 0.0
    var lastSound = 0.0
    var heardSpeech = false
    var commitTime: Double?
    var fakeFinalReadyAt: Double?
    let finalizeDelay = 0.18
    var partial = fixture.expected

    func consider(_ event: SpeechEndpoint.Event, at time: Double) {
        switch event {
        case .none:
            break
        case .prepareFinal:
            _ = gate.handle(.prepareFinal)
            if mode.earlyFinal {
                fakeFinalReadyAt = time + finalizeDelay
            }
        case .speechResumed:
            _ = gate.handle(.speechResumed)
            fakeFinalReadyAt = nil
            // After a mid-sentence pause the continuing words are still in flight.
            partial = fixture.expected
            endpoint.receivedTranscript(partial)
            gate.receivedPartial(partial)
        case .commit:
            commitTime = time
            if !mode.earlyFinal {
                fakeFinalReadyAt = time + finalizeDelay
            }
            if let ready = fakeFinalReadyAt, ready <= time {
                gate.receivedFinal(partial)
            }
            _ = gate.handle(.commit)
        }
    }

    while file.framePosition < file.length {
        try file.read(into: buffer, frameCount: count)
        try #require(buffer.frameLength > 0)
        elapsed += Double(buffer.frameLength) / format.sampleRate
        if isVoiced(buffer) {
            heardSpeech = true
            lastSound = elapsed
            // Simulate a partial that grows across a mid-sentence pause.
            if fixture.kind == .pause, elapsed < 1.0 {
                partial = fixture.name.contains("and") || fixture.name.contains("conjunction")
                    ? "Open Calendar and" : "Open Calendar"
            } else {
                partial = fixture.expected
            }
            endpoint.receivedTranscript(partial)
            gate.receivedPartial(partial)
        }
        consider(endpoint.append(buffer), at: elapsed)
        if commitTime != nil { break }
    }

    buffer.frameLength = count
    if let samples = buffer.floatChannelData {
        for channel in 0..<Int(format.channelCount) {
            samples[channel].update(repeating: 0, count: Int(count))
        }
    }
    for _ in 0..<80 where commitTime == nil {
        elapsed += Double(count) / format.sampleRate
        consider(endpoint.append(buffer), at: elapsed)
    }

    let commit = try #require(commitTime)
    let ready = fakeFinalReadyAt ?? (commit + finalizeDelay)
    let finalAt = max(commit, ready)
    let intact = heardSpeech && lastSound <= commit + 0.02 && (fixture.kind == .plain || lastSound > 1.2)
    return ReplayResult(
        endpointDelay: commit - lastSound,
        fakeFinalDelay: finalAt - lastSound,
        intact: intact
    )
}

private func isVoiced(_ buffer: AVAudioPCMBuffer) -> Bool {
    guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { return false }
    var peak: Float = 0
    for channel in 0..<Int(buffer.format.channelCount) {
        var sum: Float = 0
        let values = UnsafeBufferPointer(start: samples[channel], count: Int(buffer.frameLength))
        for sample in values { sum += sample * sample }
        peak = max(peak, sqrt(sum / Float(buffer.frameLength)))
    }
    return peak >= 0.01
}

private func summarize(_ values: [Double]) -> String {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return "n=0" }
    let median = sorted[sorted.count / 2]
    let p90Index = min(sorted.count - 1, Int(ceil(0.9 * Double(sorted.count))) - 1)
    return String(
        format: "n=%d median=%.1f p90=%.1f min=%.1f max=%.1f",
        sorted.count, median, sorted[p90Index], sorted.first!, sorted.last!
    )
}

private func appleFinalLatency(url: URL, window: TimeInterval) async throws -> Double {
    try await withCheckedThrowingContinuation { continuation in
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            continuation.resume(throwing: SpeechError.recognizerUnavailable)
            return
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let started = ContinuousClock.now
        recognizer.recognitionTask(with: request) { result, error in
            if let error {
                continuation.resume(throwing: error)
                return
            }
            if result?.isFinal == true {
                continuation.resume(returning: started.duration(to: .now) / .seconds(1) + window)
            }
        }
    }
}

private extension Duration {
    static func / (duration: Duration, seconds: Duration) -> Double {
        let lhs = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let rhs = Double(seconds.components.seconds) + Double(seconds.components.attoseconds) / 1e18
        return lhs / rhs
    }
}
