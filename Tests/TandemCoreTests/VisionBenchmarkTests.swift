import Foundation
import Testing
@testable import TandemCore

@MainActor
struct VisionBenchmarkTests {
    let frame = LiveFrame(jpeg: Data([1, 2, 3]), size: FrameSize(width: 448, height: 252),
                          capturedAt: 1, selectionMS: 2.5, encodeMS: 1.5, freshCaptureMS: 7)

    @Test func fixedPromptAndOnlyNumericalResults() throws {
        let body = VisionBenchmark.request(model: "fixture", jpeg: frame.jpeg)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let content = try #require(messages.first?["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Name the frontmost app and one visible button.")
        let image = try #require(content.last?["image_url"] as? [String: String])
        #expect(image["url"] == "data:image/jpeg;base64,AQID")
        let reply = Data(#"{"choices":[{"message":{"content":"data:image/jpeg;base64,AQID"}}],"usage":{"prompt_tokens":51}}"#.utf8)
        let metrics = try VisionBenchmark.metrics(frame: frame, response: reply, elapsed: 25.2)
        #expect(metrics == ["width": 448, "height": 252, "capture_to_selected_ms": 2.5, "encode_ms": 1.5,
                            "fresh_capture_ms": 7, "jpeg_bytes": 3, "vlm_ms": 25.2, "prompt_tokens": 51])
    }

    @Test func booleanUsageDoesNotSkewMedians() throws {
        let samples = try ["true", "false", "0", "12"].map { value in
            let reply = Data(#"{"choices":[{"message":{"content":"answer"}}],"usage":{"prompt_tokens":\#(value)}}"#.utf8)
            return try VisionBenchmark.metrics(frame: frame, response: reply, elapsed: 10)
        }
        #expect(samples.compactMap { $0["prompt_tokens"] } == [0, 12])
        #expect(VisionBenchmark.medians(samples)["prompt_tokens"] == 6)
    }

    @Test func missingUsageAndFailedAnswersDoNotBecomeZeroSamples() throws {
        let reply = Data(#"{"choices":[{"message":{"content":"Test app, Cancel"}}]}"#.utf8)
        let metrics = try VisionBenchmark.metrics(frame: frame, response: reply, elapsed: 10)
        #expect(metrics["prompt_tokens"] == nil)
        #expect(throws: AgentError.invalidBenchmarkResponse) {
            try VisionBenchmark.metrics(frame: frame, response: Data("{}".utf8), elapsed: 10)
        }
        let samples = [["vlm_ms": 1.0, "prompt_tokens": 9], ["vlm_ms": 40], ["vlm_ms": 10, "prompt_tokens": 12]]
        #expect(VisionBenchmark.medians(samples) == ["vlm_ms": 10, "prompt_tokens": 10.5])
    }

    @Test func remoteBenchmarkStopsBeforeReviewAndDoesNotPrintInputs() async {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        settings.baseURL = "https://example.org/v1"
        var rows = [[String: String]]()
        let success = await VisionBenchmark.run(settings: settings, apiKey: "", maxEdges: [448], frames: 1,
                                                confirm: { _, _, _ in Issue.record("Unexpected review"); return false },
                                                report: { rows.append($0) })
        #expect(!success)
        #expect(rows == [["event": "stopped", "reason": AgentError.remoteVision.localizedDescription]])
    }
}
