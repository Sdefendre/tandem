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

    @Test func ordinaryVisionStillKeepsItsReviewedScreenshot() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
        planner.observe(ActionResult("display", image: Data([1, 2, 3])))
        #expect(try images(planner.requestBody(liveImage: nil)) == ["data:image/jpeg;base64,AQID"])
        #expect(throws: AgentError.invalidVision) { try planner.requestBody(liveImage: Data([9])) }
    }
}
