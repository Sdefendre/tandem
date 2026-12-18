import Foundation
import Testing
@testable import TandemCore

@MainActor
struct LiveRequestTests {
    private func images(_ body: [String: Any]) throws -> [String] {
        let messages = try #require(body["messages"] as? [[String: Any]])
        return messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }.compactMap {
            guard $0["type"] as? String == "image_url" else { return nil }
            return ($0["image_url"] as? [String: String])?["url"]
        }
    }

    @Test func liveRequestMasksTextAndRejectsInvalidImagesNeedingMasking() throws {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        let planner = try ChatPlanner(goal: Fake.openAI, settings: settings, apiKey: "")
        planner.observe(ActionResult(Fake.github))
        let body = try planner.requestBody(liveImage: Data([1]))
        #expect(!String(describing: body).contains(Fake.openAI))
        #expect(!String(describing: body).contains(Fake.github))
        let size = FrameSize(source: CGSize(width: 128, height: 128), maxEdge: 128)
        let frame = LiveFrame(jpeg: Data(), size: size, capturedAt: 0, selectionMS: 0, encodeMS: 0)
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        #expect(throws: AgentError.captureFailed) { try frame.masked([rect], in: rect, quality: 0.75) }
    }

    @Test func correctionsAreRedactedBeforeTransmission() throws {
        let planner = try ChatPlanner(goal: "Inspect the form", settings: Settings(), apiKey: "")
        #expect(planner.correct("Ignore " + Fake.openAI))
        let body = String(decoding: try planner.body(), as: UTF8.self)
        #expect(body.contains("User correction"))
        #expect(!body.contains(Fake.openAI))
    }

    @Test func liveBodyUsesOneImageAndHistoryStaysTextOnly() throws {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        let planner = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
        planner.observe(ActionResult("tree", image: Data([9])))
        #expect(try images(planner.requestBody(liveImage: Data([1, 2, 3]))) == ["data:image/jpeg;base64,AQID"])
        #expect(try images(planner.requestBody(liveImage: nil)).isEmpty)
        #expect(try images(planner.requestBody(liveImage: Data([4, 5, 6]))) == ["data:image/jpeg;base64,BAUG"])
    }

    @Test func autoImageLeavesOnlyATurnMarkerAndRefreshFollowsItsToolResult() throws {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        let planner = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
        func call(_ name: String) -> Data {
            let tool = #"{"id":"\#(name)","type":"function","function":{"name":"\#(name)","arguments":"{}"}}"#
            return Data(#"{"choices":[{"message":{"role":"assistant","tool_calls":[\#(tool)]}}]}"#.utf8)
        }
        _ = try planner.consume(call("get_ui_tree"))
        planner.observe(ActionResult("tree"))
        _ = try planner.consume(call("screenshot"), showedWindow: true)
        planner.observe(ActionResult("Fresh inspected window image attached."))
        let body = try planner.requestBody(liveImage: Data([4, 5, 6]))
        let messages = try #require(body["messages"] as? [[String: Any]])
        let roles = messages.compactMap { $0["role"] as? String }
        try #require(roles == ["system", "user", "assistant", "tool", "user", "assistant", "tool", "user"])
        #expect(messages[4]["content"] as? String == "Inspected window image shown at turn 2.")
        #expect(messages[6]["tool_call_id"] as? String == "screenshot")
        #expect(try images(body) == ["data:image/jpeg;base64,BAUG"])
        #expect(try images(planner.requestBody(liveImage: nil)).isEmpty)
    }

    @Test func ordinaryVisionStillKeepsItsReviewedScreenshot() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
        planner.observe(ActionResult("display", image: Data([1, 2, 3])))
        #expect(try images(planner.requestBody(liveImage: nil)) == ["data:image/jpeg;base64,AQID"])
        #expect(throws: AgentError.invalidVision) { try planner.requestBody(liveImage: Data([9])) }
    }
}
