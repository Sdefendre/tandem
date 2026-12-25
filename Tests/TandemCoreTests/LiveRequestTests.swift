import Foundation
import AppKit
import Testing
@testable import TandemCore

func screenshotURLs(in body: [String: Any]) throws -> [String] {
    let messages = try #require(body["messages"] as? [[String: Any]])
    return messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }.compactMap {
        guard $0["type"] as? String == "image_url" else { return nil }
        return ($0["image_url"] as? [String: String])?["url"]
    }
}

@MainActor
struct LiveRequestTests {
    @Test func liveRequestMasksText() throws {
        var settings = Settings()
        settings.vision = true
        settings.liveVision = true
        let planner = try ChatPlanner(goal: Fake.openAI, settings: settings, apiKey: "")
        planner.observe(ActionResult(Fake.github))
        let body = try planner.requestBody(liveImage: Data([1]))
        #expect(!String(describing: body).contains(Fake.openAI))
        #expect(!String(describing: body).contains(Fake.github))
    }

    @Test func newlyCapturedPixelsUseMasksFromBothSides() async throws {
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        let context = try #require(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        var steps = [String]()
        let result = try await LiveObservation.freshFrame(window: rect, quality: 1, selectionMS: 0, masks: {
            steps.append("read")
            return [CGRect(x: steps.count == 1 ? 0 : 96, y: 0, width: 32, height: 128)]
        }, capture: {
            steps.append("capture")
            return try #require(context.makeImage())
        })
        #expect(steps == ["read", "capture", "read"])
        let image = try #require(NSBitmapImageRep(data: result.jpeg))
        for x in [16, 112] {
            let pixel = try #require(image.colorAt(x: x, y: 64)?.usingColorSpace(.deviceRGB))
            #expect(pixel.redComponent < 0.05)
        }
        let middle = try #require(image.colorAt(x: 64, y: 64)?.usingColorSpace(.deviceRGB))
        #expect(middle.redComponent > 0.95)
    }

    @Test func unreadableWindowStopsFreshCapture() async throws {
        await #expect(throws: AgentError.captureFailed) {
            try await LiveObservation.freshFrame(window: .zero, quality: 1, selectionMS: 0,
                masks: { throw AgentError.captureFailed }, capture: { throw AgentError.windowChanged })
        }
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
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: Data([1, 2, 3]))) == ["data:image/jpeg;base64,AQID"])
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: nil)).isEmpty)
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: Data([4, 5, 6]))) == ["data:image/jpeg;base64,BAUG"])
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
        #expect(try screenshotURLs(in: body) == ["data:image/jpeg;base64,BAUG"])
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: nil)).isEmpty)
    }

    @Test func imagePayloadPreservesBytesWithoutEscapingBase64Slashes() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "Inspect a/b", settings: settings, apiKey: "")
        let bytes = Data(repeating: 255, count: 3_000)
        planner.observe(ActionResult("display", image: bytes))
        let data = try planner.body()
        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(try screenshotURLs(in: decoded) == ["data:image/jpeg;base64," + bytes.base64EncodedString()])
        #expect(data.range(of: Data(bytes.base64EncodedString().utf8)) != nil)
    }

    @Test func toolSchemasStayScopedAcrossTurnsAndPlanners() throws {
        for live in [false, true] {
            var settings = Settings()
            settings.allowedTools = ["get_ui_tree", "screenshot", "open_app"]
            settings.vision = true
            settings.liveVision = live
            let planner = try ChatPlanner(goal: "inspect", settings: settings, apiKey: "")
            for _ in 0..<2 {
                let body = try planner.requestBody(liveImage: nil)
                let tools = try #require(body["tools"] as? [[String: Any]])
                let functions = tools.compactMap { $0["function"] as? [String: Any] }
                let names = functions.compactMap { $0["name"] as? String }
                #expect(names == (live ? ["get_ui_tree", "screenshot", "done"] : ["open_app", "get_ui_tree", "screenshot", "done"]))
                let screenshot = functions.first { $0["name"] as? String == "screenshot" }
                let description = try #require(screenshot?["description"] as? String)
                #expect(description.contains("fresh frame") == live)
                planner.observe(ActionResult("new observation"))
            }
        }
    }

    @Test func ordinaryVisionStillKeepsItsReviewedScreenshot() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
        planner.observe(ActionResult("display", image: Data([1, 2, 3])))
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: nil)) == ["data:image/jpeg;base64,AQID"])
        #expect(throws: AgentError.invalidVision) { try planner.requestBody(liveImage: Data([9])) }
    }
}
