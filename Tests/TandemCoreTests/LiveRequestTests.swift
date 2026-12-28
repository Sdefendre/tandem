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

    @Test func liveJPEGSmoothsVisibleEdgesWithoutBlendingMaskedPixels() async throws {
        let window = CGRect(x: 0, y: 0, width: 96, height: 64)
        let context = try #require(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func jpeg() async throws -> Data {
            // The two-point safety margin puts the mask boundary at x = 32.
            try await LiveObservation.freshFrame(window: window, quality: 1, selectionMS: 0,
                masks: { [CGRect(x: 0, y: 0, width: 30, height: 64)] },
                capture: { try #require(context.makeImage()) }).jpeg
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(window)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 64, y: 0, width: 32, height: 64))
        let first = try await jpeg()
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        let second = try await jpeg()
        #expect(first == second)

        let image = try #require(NSBitmapImageRep(data: first))
        #expect(image.pixelsWide == 96 && image.pixelsHigh == 64)
        let masked = try #require(image.colorAt(x: 31, y: 32)?.usingColorSpace(.deviceRGB))
        let visible = try #require(image.colorAt(x: 64, y: 32)?.usingColorSpace(.deviceRGB))
        #expect(masked.redComponent < 0.05)
        #expect(visible.redComponent > 0.05 && visible.redComponent < 0.95)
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

    @Test func ordinaryScreenshotExpiresAfterOneTurnWhileKeepingCorrections() throws {
        var settings = Settings()
        settings.vision = true
        let planner = try ChatPlanner(goal: "Inspect the dialog", settings: settings, apiKey: "")
        let shotCall = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"s1","type":"function","function":{"name":"screenshot","arguments":"{}"}}]}}]}"#
        let waitCall = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"w1","type":"function","function":{"name":"wait","arguments":"{\"milliseconds\":1000}"}}]}}]}"#
        _ = try planner.consume(Data(shotCall.utf8))
        planner.observe(ActionResult("display", image: Data([1, 2, 3])))
        _ = planner.correct("check the bottom button")
        #expect(try screenshotURLs(in: planner.requestBody(liveImage: nil)) == ["data:image/jpeg;base64,AQID"])

        _ = try planner.consume(Data(waitCall.utf8))
        let afterTurn = try planner.requestBody(liveImage: nil)
        #expect(try screenshotURLs(in: afterTurn).isEmpty)
        let messages = try #require(afterTurn["messages"] as? [[String: Any]])
        let userTurn = try #require(messages.first {
            ($0["content"] as? [[String: Any]])?.contains { ($0["text"] as? String)?.contains("Screenshot shown") == true } == true
        })
        let texts = try #require((userTurn["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String })
        #expect(texts.first == "Screenshot shown at turn 2.")
        #expect(texts.last == "User correction while running: check the bottom button")
    }

    @Test func activeHistoryCompactsOlderToolOutputsWhilePreservingRecentTurnsAndRedaction() throws {
        let planner = try ChatPlanner(goal: "Inspect a large window", settings: Settings(), apiKey: "")
        let secret = Fake.openAI
        for step in 1...10 {
            let call = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"c\#(step)","type":"function","function":{"name":"get_ui_tree","arguments":"{}"}}]}}]}"#
            _ = try planner.consume(Data(call.utf8))
            let payload = "Turn \(step) prefix \(secret) " + String(repeating: "x", count: 7_000) + " tail-\(step)"
            planner.observe(ActionResult(payload))
        }
        let body = try planner.requestBody(liveImage: nil)
        let encoded = try ChatTransport.encode(body)
        #expect(String(decoding: encoded, as: UTF8.self).contains(secret) == false)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let tools = messages.filter { $0["role"] as? String == "tool" }
        #expect(tools.count == 10)
        #expect(tools.compactMap { $0["tool_call_id"] as? String } == (1...10).map { "c\($0)" })
        // Older tool outputs are compacted while the most recent four remain intact.
        for old in tools.prefix(6) {
            let text = try #require(old["content"] as? String)
            #expect(text.contains("[Earlier tool output omitted to stay within history budget]"))
            #expect(text.contains("[REDACTED_API_KEY]"))
            #expect(text.count < 500)
        }
        for (offset, recent) in tools.suffix(4).enumerated() {
            let step = offset + 7
            let text = try #require(recent["content"] as? String)
            #expect(text.hasSuffix("tail-\(step)"))
            #expect(text.contains("[REDACTED_API_KEY]"))
        }
        let totalToolChars = tools.reduce(0) { $0 + (($1["content"] as? String)?.count ?? 0) }
        #expect(totalToolChars <= ChatPlanner.activeToolBudget)
    }

    @Test func cachedMessageRedactionStillMasksSplitSecretsAcrossCorrections() throws {
        let lines = Fake.pem.split(separator: "\n", maxSplits: 1).map(String.init)
        let planner = try ChatPlanner(goal: lines[0], settings: Settings(), apiKey: "")
        _ = planner.correct(lines[1])
        let encoded = String(decoding: try planner.body(), as: UTF8.self)
        #expect(!encoded.contains("NOTAREALKEY"))
        #expect(encoded.contains("[REDACTED_PRIVATE_KEY]"))
    }
}
