import AppKit
import MCP
import Testing
@testable import TandemCore
@testable import TandemMCP

@MainActor
private final class Recorder: Executor {
    var target = "Editor (42) window 1"
    var executed: [Action] = []
    var response = ActionResult("OK")
    var error: (any Error)?

    func context(for action: Action) -> String { target }
    func execute(_ action: Action) async throws -> ActionResult {
        executed.append(action)
        if let error { throw error }
        return response
    }
}

@MainActor
struct ToolCallTests {
    @Test func denialPreventsEveryMutationAndSensitiveRead() async throws {
        var settings = Settings()
        settings.vision = true
        let executor = Recorder()
        var reviewed: [Action] = []
        let host = ToolHost(settings: settings, executor: executor) { action, _, _ in
            reviewed.append(action)
            return false
        }
        let cases: [(Action, [String: Value])] = [
            (.openFolder("Home"), ["folder": "Home"]),
            (.createNote("hello"), ["text": "hello"]),
            (.openURL("https://example.org"), ["url": "https://example.org"]),
            (.openApp("Editor"), ["name": "Editor"]),
            (.getUITree, [:]),
            (.press("e2"), ["id": "e2"]),
            (.setValue(id: "e2", value: "v"), ["id": "e2", "value": "v"]),
            (.typeText("hello"), ["text": "hello"]),
            (.keyCombo("cmd+n"), ["keys": "cmd+n"]),
            (.keyCombo("return"), ["keys": "return"]),
            (.clickAt(x: 3, y: 4), ["x": 3, "y": 4]),
            (.scroll(direction: .up, amount: 1), ["direction": "up", "amount": 1]),
            (.scroll(direction: .left, amount: 4, id: "e3"), ["direction": "left", "amount": 4, "id": "e3"]),
            (.screenshot, [:]),
            (.runAppleScript("return 1"), ["script": "return 1"])
        ]
        let tools = try TandemMCPServer.tools(for: settings)
        for (action, args) in cases {
            let tool = try #require(tools.first { $0.name == action.name })
            #expect(tool.annotations.readOnlyHint == (action == .getUITree || action == .screenshot))
            let result = try await TandemMCPServer.call(.init(name: action.name, arguments: args), host: host)
            #expect(result == .error("Approval declined."), "\(action.name)")
        }
        #expect(reviewed == cases.map(\.0))
        #expect(executor.executed.isEmpty)
    }

    @Test func missingAnnotationsIdentifyTheTool() {
        do {
            _ = try TandemMCPServer.annotations(for: "new_tool")
            Issue.record("Expected a missing annotations error")
        } catch {
            #expect(error.localizedDescription == "Missing MCP annotations for new_tool.")
        }
    }

    @Test func appListingWaitAndOverlayCallsSkipReview() async throws {
        let tools = try TandemMCPServer.tools(for: Settings())
        let executor = Recorder()
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in
            Issue.record("Unexpected review")
            return false
        }
        for request: CallTool.Parameters in [
            .init(name: "list_apps"), .init(name: "wait", arguments: ["milliseconds": 1]),
            .init(name: "highlight", arguments: ["id": "e2"]),
            .init(name: "annotate", arguments: ["marks": [["kind": "circle", "id": "e2"]]]),
            .init(name: "clear_annotations")
        ] {
            let tool = try #require(tools.first { $0.name == request.name })
            #expect(tool.annotations.readOnlyHint == (request.name == "list_apps" || request.name == "wait"))
            let result = try await TandemMCPServer.call(request, host: host)
            #expect(result == .text("OK"))
        }
        #expect(executor.executed == [.listApps, .wait(milliseconds: 1), .highlight("e2"),
                                      .annotate([.circle(id: "e2")]), .clearAnnotations])
    }

    @Test func unverifiedJPEGIsRefused() async throws {
        var settings = Settings()
        settings.vision = true
        let executor = Recorder()
        executor.response = ActionResult("unmasked", image: Data([0xff, 0xd8, 0xff, 0xd9]))
        let host = ToolHost(settings: settings, executor: executor) { _, _, _ in true }
        let result = try await TandemMCPServer.call(.init(name: "screenshot"), host: host)
        #expect(result.isError)
        #expect(result.content.count == 1)
        #expect(result.content.first?.textValue != nil)
    }
}

private let fakeKey = "sk-" + String(repeating: "FAKE", count: 8)

private struct TestError: LocalizedError {
    var errorDescription: String? { "Failed with \(fakeKey)" }
}

@MainActor
private func withClient(_ host: ToolHost, _ test: (Client) async throws -> Void) async throws {
    let pair = InMemoryTransport.makePair()
    let server = try await TandemMCPServer.start(host: host, transport: pair.server)
    let client = Client(name: "TandemTests", version: "1")
    do {
        _ = try await client.connect(transport: pair.client)
        try await test(client)
    } catch {
        await client.disconnect()
        try await server.waitUntilFinished()
        throw error
    }
    await client.disconnect()
    try await server.waitUntilFinished()
}

extension ToolCallTests {
    @Test func listMatchesTheStrictPlannerSchemas() async throws {
        let expected: Set<String> = [
            "open_folder", "create_note", "open_url", "list_apps", "open_app", "get_ui_tree",
            "press", "set_value", "type_text", "key_combo", "click_at", "highlight", "scroll",
            "run_applescript", "wait", "annotate", "clear_annotations"
        ]
        let host = ToolHost(settings: Settings(), executor: Recorder()) { _, _, _ in false }
        try await withClient(host) { client in
            let tools = try await client.listTools().tools
            #expect(Set(tools.map(\.name)) == expected)
            #expect(tools.count == expected.count)
            for tool in tools {
                let original = try #require(TandemCore.Tool.all.first { $0.name == tool.name })
                #expect(tool.description == original.description)
                let schema = try #require(tool.inputSchema.objectValue)
                #expect(schema["type"] == "object")
                #expect(schema["additionalProperties"] == false)
                #expect(schema["required"] == .array(original.fields.keys.sorted().map(Value.string)))
                if tool.name == "annotate" {
                    let fields = try #require(schema["properties"]?.objectValue)
                    #expect(fields["replace"]?.objectValue?["type"] == "boolean")
                    let marks = try #require(fields["marks"]?.objectValue)
                    #expect(marks["maxItems"] == .int(AnnotationStore.limit))
                    #expect(marks["items"]?.objectValue?["additionalProperties"] == false)
                } else if tool.name == "scroll" {
                    #expect(schema["properties"] == [
                        "direction": ["type": "string"], "amount": ["type": "integer"],
                        "id": ["type": "string", "pattern": "^e[1-9][0-9]{0,5}$"]
                    ])
                } else {
                    #expect(schema["properties"] == .object(original.fields.mapValues { ["type": .string($0)] }))
                }
            }
        }
    }

    @Test func reviewedActionRunsExactlyOnceAndSharesOnlyDisclosedChanges() async throws {
        for allowTree in [true, false] {
            let executor = Recorder()
            let report = ChangeReport(summary: "1 change: hello \(fakeKey)", counts: "1 change", hasChanges: true)
            executor.response = ActionResult(report.summary, change: report)
            var settings = Settings()
            if !allowTree { settings.allowedTools = ["type_text"] }
            var reviews = 0
            let text = "a\u{202e}b\nc"
            let host = ToolHost(settings: settings, executor: executor) { action, reason, disclosure in
                reviews += 1
                #expect(executor.executed.isEmpty)
                #expect(action == .typeText(text))
                let review = ApprovalDialog.review(action, reason: reason)
                #expect(review.contains(executor.target))
                #expect(review.hasPrefix(action.reviewText))
                #expect(review.contains("⟨U+202E⟩") && review.contains("⏎"))
                #expect(disclosure == (allowTree ? Policy.changeNotice : nil))
                return true
            }
            try await withClient(host) { client in
                let result = try await client.callTool(name: "type_text", arguments: ["text": .string(text)])
                #expect(!result.isError)
                let expected = allowTree ? "1 change: hello [REDACTED_API_KEY]" : report.withheld.summary
                #expect(result.content == [.text(expected)])
            }
            #expect(reviews == 1)
            #expect(executor.executed == [.typeText(text)])
        }
    }

    @Test func changedTargetAndConcurrentRequestsCannotUsePendingApproval() async throws {
        let executor = Recorder()
        let review = AsyncStream<Void>.makeStream()
        let decision = AsyncStream<Bool>.makeStream()
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in
            review.continuation.yield()
            var replies = decision.stream.makeAsyncIterator()
            return await replies.next() ?? false
        }
        let pending = Task {
            defer { review.continuation.finish() }
            return try await TandemMCPServer.call(.init(name: "press", arguments: ["id": "e2"]), host: host)
        }
        defer { decision.continuation.finish() }
        var started = review.stream.makeAsyncIterator()
        try #require(await started.next() != nil)
        let nested = try await host.call("list_apps", arguments: "{}")
        #expect(nested.failed)
        executor.target = "Editor (42) window 2"
        decision.continuation.yield(true)
        let result = try await pending.value
        #expect(result == .error("Target changed during approval."))
        #expect(executor.executed.isEmpty)
        let next = try await host.call("list_apps", arguments: "{}")
        #expect(!next.failed)
    }

    @Test func cancelledReviewCannotExecute() async throws {
        let executor = Recorder()
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }
        let task = Task { try await host.call("open_app", arguments: #"{"name":"Editor"}"#) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(executor.executed.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func shutdownBoundsAnUnresponsiveReview() async throws {
        let executor = Recorder()
        let entered = AsyncStream<Void>.makeStream()
        // Keep the review pending across client cancellation, even if the test is slow to disconnect.
        let release = AsyncStream<Void>.makeStream()
        let review = Task { for await _ in release.stream {} }
        defer { release.continuation.finish() }
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in
            entered.continuation.yield()
            await review.value
            return false
        }
        do {
            try await withTaskCancellationHandler {
                try await withClient(host) { client in
                    let call = Task {
                        defer { entered.continuation.finish() }
                        return try await client.callTool(name: "get_ui_tree")
                    }
                    var events = entered.stream.makeAsyncIterator()
                    try #require(await events.next() != nil)
                    await client.disconnect()
                    _ = await call.result
                }
            } onCancel: {
                release.continuation.finish()
            }
            Issue.record("Expected the cleanup deadline to expire")
        } catch MCPError.internalError(let message) {
            #expect(message == "Timed out waiting for tool cleanup.")
        }
        #expect(executor.executed.isEmpty)
    }

    @Test func rejectedCallsAreInvalidParamsWithoutReviewOrExecution() async throws {
        let executor = Recorder()
        var settings = Settings()
        settings.allowedTools = ["wait", "type_text", "done", "get_ui_tree", "screenshot"]
        let host = ToolHost(settings: settings, executor: executor) { _, _, _ in
            Issue.record("Invalid call reached review")
            return false
        }
        let cases: [(String, [String: Value])] = [
            (fakeKey, [:]), ("done", ["message": "ok"]), ("list_apps", [:]), ("screenshot", [:]),
            ("wait", [:]), ("wait", ["milliseconds": true]),
            ("wait", ["milliseconds": 1.5]), ("wait", ["milliseconds": 1, "extra": .string(fakeKey)]),
            ("type_text", ["text": .null])
        ]
        try await withClient(host) { client in
            let tools = try await client.listTools().tools
            #expect(Set(tools.map(\.name)) == ["type_text", "wait", "get_ui_tree"])
            for (name, arguments) in cases {
                do {
                    _ = try await client.callTool(name: name, arguments: arguments)
                    Issue.record("Expected invalid params")
                } catch MCPError.invalidParams(let message) {
                    #expect(message?.isEmpty == false)
                    #expect(message?.contains(fakeKey) == false)
                }
            }
        }
        #expect(executor.executed.isEmpty)
    }

    @Test func invalidValuesReturnActionableToolErrorsBeforeReview() async throws {
        let executor = Recorder()
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in
            Issue.record("Invalid value reached review")
            return false
        }
        let cases: [(String, [String: Value], String)] = [
            ("annotate", ["marks": [["kind": "label", "id": "e2"]]], "text"),
            ("annotate", ["marks": [["kind": "circle", "id": "e2"]], "replace": 1], "replace"),
            ("wait", ["milliseconds": 0], "5000"), ("wait", ["milliseconds": 5001], "5000"),
            ("scroll", ["amount": 51, "direction": "left"], "50"),
            ("scroll", ["amount": 0, "direction": "up"], "50"),
            ("scroll", ["amount": 1, "direction": .string(fakeKey)], "direction"),
            ("click_at", ["x": -100_001, "y": 0], "100000"),
            ("type_text", ["text": "a\u{0}b"], "NUL"),
            ("type_text", ["text": .string(String(repeating: "a", count: 16_385))], "16384")
        ]
        try await withClient(host) { client in
            for (name, arguments, hint) in cases {
                let result = try await client.callTool(name: name, arguments: arguments)
                #expect(result.isError)
                let message = try #require(result.content.first?.textValue)
                #expect(message.contains(hint))
                #expect(!message.contains(fakeKey))
            }
        }
        #expect(executor.executed.isEmpty)
    }

    @Test func redactsTextTreesAndFailuresAndDropsUnrequestedImages() async throws {
        let executor = Recorder()
        let host = ToolHost(settings: Settings(), executor: executor) { _, _, _ in true }
        try await withClient(host) { client in
            for name in ["list_apps", "get_ui_tree"] {
                executor.response = ActionResult("Value \(fakeKey)", image: Data([0xff, 0xd8, 0xff]))
                let result = try await client.callTool(name: name)
                #expect(result.content == [.text("Value [REDACTED_API_KEY]")])
            }
            executor.response = ActionResult("Failure \(fakeKey)", failed: true)
            let failed = try await client.callTool(name: "get_ui_tree")
            #expect(failed.isError && failed.content == [.text("Failure [REDACTED_API_KEY]")])
            executor.error = TestError()
            let thrown = try await client.callTool(name: "list_apps")
            #expect(thrown.isError && thrown.content == [.text("Failed with [REDACTED_API_KEY]")])
        }
    }

    @Test func visionReturnsOnlyMaskedPixels() async throws {
        // An artificial white screen with a fake key in the top-left. No real capture or TCC grants.
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let box = SecretRedactor.TextBox(text: fakeKey, frame: CGRect(x: 4, y: 4, width: 24, height: 24), parent: 1)
        let frames = try #require(SecretRedactor.cover([box]))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        let screen = try #require(context.makeImage())
        let image = try #require(SecretRedactor.Screenshot(screen, display: bounds, covering: frames))
        let executor = Recorder()
        executor.response = ActionResult("Screen \(fakeKey)", screenshot: image)
        var settings = Settings()
        settings.vision = true
        settings.allowedTools = ["screenshot", "get_ui_tree", "done"]
        let host = ToolHost(settings: settings, executor: executor) { action, _, _ in action == .screenshot }
        try await withClient(host) { client in
            let tools = try await client.listTools().tools
            #expect(Set(tools.map(\.name)) == ["screenshot", "get_ui_tree"])
            let result = try await client.callTool(name: "screenshot")
            #expect(!result.isError)
            #expect(result.content.first == .text("Screen [REDACTED_API_KEY]"))
            try #require(result.content.count == 2)
            guard case .image(let bytes, "image/jpeg", _, _) = result.content[1] else {
                Issue.record("Expected a JPEG")
                return
            }
            let bitmap = try #require(NSBitmapImageRep(data: bytes))
            let masked = try #require(bitmap.colorAt(x: 16, y: 16)?.usingColorSpace(.deviceRGB))
            let clear = try #require(bitmap.colorAt(x: 16, y: 48)?.usingColorSpace(.deviceRGB))
            #expect(masked.brightnessComponent < 0.05)
            #expect(clear.brightnessComponent > 0.95)
        }
        #expect(executor.executed == [.screenshot])
    }
}
