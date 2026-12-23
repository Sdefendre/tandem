#!/bin/sh
# Rebuild the end-of-speech fixtures with `say` and replay them through
# Tandem's silence detector. Safe to rerun on a real Mac.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
OUT=${TANDEM_EOS_FIXTURES:-"$ROOT/dist/end-of-speech"}
VOICE=${TANDEM_EOS_VOICE:-Samantha}
mkdir -p "$OUT/parts"

say -v "$VOICE" -o "$OUT/plain.aiff" "Can you please open my calculator?"
say -v "$VOICE" -o "$OUT/pause300.aiff" "Open Calendar [[slnc 300]] and then open Mail"
say -v "$VOICE" -o "$OUT/pause500.aiff" "Open Calendar [[slnc 500]] and then open Mail"
say -v "$VOICE" -o "$OUT/conjunction.aiff" "Open Calendar and [[slnc 500]] then open Mail"
say -v "$VOICE" -o "$OUT/parts/calendar.aiff" "Open Calendar"
say -v "$VOICE" -o "$OUT/parts/mail.aiff" "and then open Mail"
say -v "$VOICE" -o "$OUT/parts/calendar-and.aiff" "Open Calendar and"
say -v "$VOICE" -o "$OUT/parts/then-mail.aiff" "then open Mail"

# Convert, append one second of trailing silence, and build exact 300/500 ms pauses.
swift - "$OUT" <<'SWIFT'
import AVFoundation
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])

func load(_ url: URL) throws -> ( [Float], Double) {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    let count = Int(buffer.frameLength)
    let channel = buffer.floatChannelData![0]
    return (Array(UnsafeBufferPointer(start: channel, count: count)), format.sampleRate)
}

func writeWAV(_ url: URL, samples: [Float], sampleRate: Double) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { source in
        buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
    }
    try file.write(from: buffer)
}

func withTail(_ source: URL, _ destination: URL) throws {
    let (samples, rate) = try load(source)
    try writeWAV(destination, samples: samples + [Float](repeating: 0, count: Int(rate)), sampleRate: rate)
}

func concat(_ first: URL, silenceMs: Int, _ second: URL, _ destination: URL) throws {
    let (left, rate) = try load(first)
    let (right, rate2) = try load(second)
    precondition(rate == rate2)
    let gap = [Float](repeating: 0, count: Int(rate * Double(silenceMs) / 1_000))
    let tail = [Float](repeating: 0, count: Int(rate))
    try writeWAV(destination, samples: left + gap + right + tail, sampleRate: rate)
}

try withTail(root.appendingPathComponent("plain.aiff"), root.appendingPathComponent("plain.wav"))
try withTail(root.appendingPathComponent("pause300.aiff"), root.appendingPathComponent("pause300.wav"))
try withTail(root.appendingPathComponent("pause500.aiff"), root.appendingPathComponent("pause500.wav"))
try withTail(root.appendingPathComponent("conjunction.aiff"), root.appendingPathComponent("conjunction.wav"))
try concat(
    root.appendingPathComponent("parts/calendar.aiff"),
    silenceMs: 300,
    root.appendingPathComponent("parts/mail.aiff"),
    root.appendingPathComponent("exact300.wav")
)
try concat(
    root.appendingPathComponent("parts/calendar.aiff"),
    silenceMs: 500,
    root.appendingPathComponent("parts/mail.aiff"),
    root.appendingPathComponent("exact500.wav")
)
try concat(
    root.appendingPathComponent("parts/calendar-and.aiff"),
    silenceMs: 500,
    root.appendingPathComponent("parts/then-mail.aiff"),
    root.appendingPathComponent("exact500-and.wav")
)
print("Wrote fixtures to", root.path)
SWIFT

cd "$ROOT"
TANDEM_EOS_BENCHMARK=1 TANDEM_EOS_FIXTURES="$OUT" swift test --filter EndOfSpeechBenchmarkTests

# Live Apple Speech needs Microphone/Speech grants. Do not prompt from this script.
AUTH=$(swift -e 'import Speech; print(SFSpeechRecognizer.authorizationStatus().rawValue)')
if [ "$AUTH" = "3" ]; then
  TANDEM_EOS_APPLE_SPEECH=1 TANDEM_EOS_FIXTURES="$OUT" swift test --filter measureAppleSpeechFinalLatencyIfAuthorized
else
  echo "Apple Speech authorization status is $AUTH (3 is authorized). Live final-transcript latency was not measured."
fi
