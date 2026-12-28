import Foundation
import Testing
@testable import TandemCore

private final class Stub: URLProtocol, @unchecked Sendable {
    @MainActor static var respond: (Stub) -> Void = { _ in Issue.record("Unexpected request") }
    let stopped = AsyncStream<Void>.makeStream()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Task { @MainActor in Self.respond(self) } }
    override func stopLoading() { stopped.continuation.finish() }

    var body: [String: Any] {
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            return (try? JSONSerialization.jsonObject(with: stream) as? [String: Any]) ?? [:]
        }
        return (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
    }

    func start(_ status: Int = 200, type: String = "text/event-stream; charset=utf-8") {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(_ text: String) { client?.urlProtocol(self, didLoad: Data(text.utf8)) }
    func end() { client?.urlProtocolDidFinishLoading(self) }
}

private let list = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"list_apps","arguments":"{}"}}]}}]}"# + "\r\n\r\n"
private let sensitive = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"b","function":{"name":"type_text","arguments":"{\"text\":\"test\"}"}}]}}]}"# + "\n\n"
private let finish = #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"# + "\n\n"
private let json = #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"type":"function","id":"a","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct StreamingPlannerTests {
    @Test func defaultTransportTimeoutMatchesTheConfiguredRunDeadline() {
        var settings = Settings()
        settings.timeoutSeconds = 125
        #expect(ChatPlanner.session(for: settings).configuration.timeoutIntervalForRequest == 125)

        settings.timeoutSeconds = 9_999
        #expect(ChatPlanner.session(for: settings).configuration.timeoutIntervalForRequest == 1_800)
    }

    private func planner(_ settings: Settings = Settings(), apiKey: String = "", goal: String = "test",
                         onEvent: @escaping Trail = { _ in }, respond: @escaping (Stub) -> Void) throws -> ChatPlanner {
        let config = URLSessionConfiguration.ephemeral
        // Bound the test as a whole. A short request timeout races the stub's main-actor callback.
        config.protocolClasses = [Stub.self]
        Stub.respond = respond
        return try ChatPlanner(goal: goal, settings: settings, apiKey: apiKey, session: URLSession(configuration: config),
                               onEvent: onEvent)
    }

    @Test func earlyDoneRequiresAClarificationOrBlocker() async throws {
        for (summary, allowed) in [
            ("Created the Permissions note.", false), ("I created the note. Anything else?", false),
            ("Saved the failed builds list.", false), ("I created the note you need today.", false),
            ("Blocked the sender.", false), ("Blocked: no account selected.", true),
            ("Which report.pdf should I use?", true),
            ("Which account should I use?", true), ("Blocked by missing permission.", true),
            ("I can't create the note without access.", true), ("Permission denied.", true)
        ] {
            let fixture = Fixture([])
            let chat = try planner(goal: "Create a note called Permissions") { stub in
                stub.start(type: "application/json")
                stub.send(#"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"a","type":"function","function":{"name":"done","arguments":"{\"message\":\"\#(summary)\"}"}}]}}]}"#)
                stub.end()
            }
            let finished = await fixture.run(planner: chat)
            #expect(finished == allowed, "\(summary)")
            #expect(fixture.actions.isEmpty)
            if allowed {
                #expect(fixture.completion == summary)
            } else {
                #expect(fixture.completion == nil)
                #expect(fixture.reason == "The requested desktop action was not attempted.")
            }
        }
    }

    @Test func dispatchesBeforeDoneOrEndOfConnection() async throws {
        let planner = try planner { stub in
            let body = stub.body
            #expect(body["stream"] as? Bool == true)
            #expect(body["parallel_tool_calls"] as? Bool == false)
            stub.start()
            stub.send(": keep-alive\r\n\r\n" + list + finish)
            // Deliberately leave the connection open.
        }
        #expect(try await planner.next() == .listApps)
    }

    @Test func sseMetadataMultilineDataAndLineEndings() async throws {
        for separator in ["\r", "\r\n", "\n"] {
            let planner = try planner { stub in
                stub.start()
                let lines = [
                    "\u{FEFF}event: ping", "data: keep-alive", "",
                    ": ping", "id: 3", "event: message", "retry: 500", "",
                    "extension: ignored", "colonless", "data", "",
                    #"data: {"choices":[],"prompt_filter_results":[]}"#, "",
                    #"data: {"choices":["#, ": comment",
                    #"data: {"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#, "",
                    #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#, "", ""
                ]
                for line in lines.dropLast() { stub.send(line + separator) }
                stub.end()
            }
            #expect(try await planner.next() == .listApps)
        }
    }

    @Test func acceptsOneHeavilyEscapedCallAtTheArgumentLimit() async throws {
        let count = Tool.maxArgumentBytes - #"{"text":""}"#.utf8.count
        let escaped = String(repeating: #"\u0061"#, count: count)
        let planner = try planner { stub in
            stub.start()
            stub.send(sensitive.replacingOccurrences(of: "test", with: escaped) + finish)
            stub.end()
        }
        #expect(try await planner.next() == .typeText(String(repeating: "a", count: count)))
    }

    @Test func badFirstEventOrOversizedLineStopsBeforeAnyCall() async throws {
        for prefix in ["data: broken\n\n", "event: error\n", "event: error\n\n",
                       ":" + String(repeating: "a", count: Tool.maxArgumentBytes * 7) + "\n\n"] {
            let planner = try planner { stub in
                stub.start()
                stub.send(prefix + list + finish)
                stub.end()
            }
            let fixture = Fixture([])
            fixture.settings.maxSteps = 1
            #expect(await fixture.run(planner: planner) == false)
            #expect(fixture.calls.isEmpty && fixture.actions.isEmpty)
            #expect(fixture.reason == "Invalid or incomplete event stream from the model provider.")
        }
    }

    @Test func reportsTextIncrementallyAfterAnObservation() async throws {
        var connection: Stub?
        var fragments = [String]()
        let planner = try planner(onEvent: { event in
            guard case .assistantText(let fragment) = event else { return }
            fragments.append(fragment)
            if fragments.count == 1 {
                connection?.send(#"data: {"choices":[{"delta":{"content":"running."},"finish_reason":"stop"}]}"# + "\n\n")
            }
        }) { stub in
            stub.start()
            if connection == nil {
                stub.send(list + finish)
            } else {
                stub.send(#"data: {"choices":[{"delta":{"content":"Safari is "}}]}"# + "\n\n")
            }
            connection = stub
        }
        let fixture = Fixture([])
        #expect(await fixture.run(planner: planner))
        #expect(fragments == ["Safari is ", "running."])
        #expect(fixture.calls == [.listApps, .done("Safari is running.")])
        #expect(fixture.actions == [.listApps])
    }

    @Test func shortNarrationStreamsImmediatelyWithALongKey() async throws {
        var fragments = [String]()
        let narration = ["Checking which ", "apps are running…"]
        let planner = try planner(apiKey: String(repeating: "MARKER", count: 20), onEvent: { event in
            if case .assistantText(let text) = event { fragments.append(text) }
        }) { stub in
            stub.start()
            for part in narration {
                stub.send(#"data: {"choices":[{"delta":{"content":"\#(part)"}}]}"# + "\n\n")
            }
            stub.send(list + finish)
            stub.end()
        }
        #expect(try await planner.next() == .listApps)
        #expect(fragments == narration)
    }

    @Test func holdsBackSplitMarkerAndFlushesOnlySafeText() async throws {
        for echo in [true, false] {
            var fragments = [String]()
            let planner = try planner(apiKey: "MARKER", onEvent: { event in
                if case .assistantText(let fragment) = event { fragments.append(fragment) }
            }) { stub in
                stub.start()
                for part in ["safe MAR", "KE", echo ? "R" : "T"] {
                    stub.send(#"data: {"choices":[{"delta":{"content":"\#(part)"}}]}"# + "\n\n")
                }
                stub.send(list + finish)
                stub.end()
            }
            if echo {
                await #expect(throws: AgentError.invalidResponse) { try await planner.next() }
                #expect(fragments.joined() == "safe ")
            } else {
                #expect(try await planner.next() == .listApps)
                #expect(fragments == ["safe ", "MARKET"])
            }
        }
    }

    @Test(arguments: [false, true])
    func correctionSupersedesTypingBeforeDispatch(duringReview: Bool) async throws {
        let corrections = Corrections()
        let fixture = Fixture([])
        let revision = "Do not type anything"
        var requests = 0, reviews = 0
        var applied = [String]()
        let chat = try planner(goal: "Type a draft") { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                if !duringReview { corrections.add(revision) }
                stub.send(sensitive + finish)
            } else {
                let messages = stub.body["messages"] as? [[String: Any]] ?? []
                #expect(messages.suffix(3).compactMap { $0["role"] as? String } == ["assistant", "tool", "user"])
                let result = messages.dropLast().last
                #expect(result?["tool_call_id"] as? String == "b")
                #expect((result?["content"] as? String)?.contains("not executed") == true)
                #expect((messages.last?["content"] as? String)?.contains(revision) == true)
                stub.send(#"data: {"choices":[{"delta":{"content":"Left untouched."},"finish_reason":"stop"}]}"# + "\n\n")
            }
            stub.end()
        }
        let ok = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), corrections: corrections,
            onEvent: { if case .corrected(let text) = $0 { applied.append(text) } },
            confirm: { _, _, _ in
                reviews += 1
                if duringReview { corrections.add(revision) }
                return true
            })
        #expect(ok && fixture.actions.isEmpty)
        #expect(reviews == (duringReview ? 1 : 0))
        #expect(requests == 2 && applied == [revision])
    }

    @Test func supersedingOnlyTheSecondActionPreservesTheFirstSuccess() async throws {
        let corrections = Corrections()
        let fixture = Fixture([])
        var requests = 0
        let chat = try planner(goal: "Type a draft") { stub in
            requests += 1
            stub.start()
            switch requests {
            case 1: stub.send(sensitive + finish)
            case 2:
                corrections.add("Wait, just tell me the title")
                stub.send(sensitive.replacingOccurrences(of: #""id":"b""#, with: #""id":"c""#) + finish)
            default:
                stub.send(#"data: {"choices":[{"delta":{"content":"Report."},"finish_reason":"stop"}]}"# + "\n\n")
            }
            stub.end()
        }
        var stopped: String?
        let ok = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), corrections: corrections,
            onEvent: { if case .stopped(let reason) = $0 { stopped = reason } }, confirm: { _, _, _ in true })
        #expect(ok && stopped == nil)
        #expect(requests == 3 && fixture.actions == [.typeText("test")])
    }

    @Test func sensitiveCallRequiresApprovalAfterFinish() async throws {
        let planner = try planner { stub in
            stub.start()
            stub.send(sensitive + finish)
        }
        let fixture = Fixture([])
        var approvals = [Action]()
        let success = await fixture.run(planner: planner) { action, _, _ in
            approvals.append(action)
            return false
        }
        #expect(!success)
        #expect(approvals == [.typeText("test")])
        #expect(fixture.actions.isEmpty)
    }

    @Test func listAndDoneInOneResponseFailInBothModes() async throws {
        let done = #"{"type":"function","id":"b","function":{"name":"done","arguments":"{\"message\":\"ok\"}"}}"#
        let next = #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,\#(done.dropFirst())]}}]}"# + "\n\n"
        let buffered = json.replacingOccurrences(of: "}]}}", with: "}," + done + "]}}")
        for streaming in [true, false] {
            var settings = Settings()
            settings.streaming = streaming
            let planner = try planner(settings) { stub in
                stub.start(type: streaming ? "text/event-stream" : "application/json")
                stub.send(streaming ? list + next + finish : buffered)
                stub.end()
            }
            let fixture = Fixture([])
            #expect(await fixture.run(planner: planner) == false)
            #expect(fixture.reason == AgentError.invalidResponse.localizedDescription)
            #expect(fixture.calls.isEmpty)
            #expect(fixture.actions.isEmpty)
        }
    }

    @Test func invalidOrAbortedStreamNeverDispatchesOrRetries() async throws {
        for stream in [
            list, list + "data: [DONE]\n\n", list + "data: broken\n\n" + finish,
            list.replacingOccurrences(of: "{}", with: "{") + finish,
            list + finish.replacingOccurrences(of: "tool_calls", with: "length"),
            list + finish.replacingOccurrences(of: "}]", with: "},]")
        ] {
            var requests = 0
            let planner = try planner { stub in
                requests += 1
                stub.start()
                stub.send(stream)
                stub.end()
            }
            let fixture = Fixture([])
            let result = await fixture.run(planner: planner)
            #expect(!result)
            #expect(requests == 1)
            #expect(fixture.calls.isEmpty)
            #expect(fixture.actions.isEmpty)
            #expect(fixture.reason == AgentError.invalidResponse.localizedDescription ||
                    fixture.reason == AgentError.invalidStream.localizedDescription ||
                    fixture.reason == AgentError.invalidCall.localizedDescription)
        }
    }

    @Test func stopCancelsTheOpenRequest() async throws {
        let (ready, signal) = AsyncStream<Void>.makeStream()
        var connection: Stub?
        let planner = try planner(onEvent: { event in
            if case .assistantText = event { signal.finish() }
        }) { stub in
            connection = stub
            stub.start()
            stub.send(list + #"data: {"choices":[{"delta":{"content":"still streaming"}}]}"# + "\n\n")
        }
        let fixture = Fixture([])
        let task = Task { await fixture.run(planner: planner) }
        // The call has valid JSON but the planner has not seen a boundary.
        for await _ in ready {}
        let stopped = try #require(connection?.stopped.stream)
        task.cancel()
        #expect(await task.value == false)
        for await _ in stopped {}
        #expect(fixture.reason == "Cancelled.")
        #expect(fixture.calls.isEmpty)
        #expect(fixture.actions.isEmpty)
    }

    @Test func stopDuringApprovalCannotExecuteEvenIfConfirmReturnsTrue() async throws {
        let (approving, entered) = AsyncStream<Void>.makeStream()
        var connection: Stub?
        let planner = try planner { stub in
            connection = stub
            stub.start()
            stub.send(sensitive + finish) // Leave the server open without [DONE].
        }
        let fixture = Fixture([])
        let task = Task {
            await fixture.run(planner: planner) { _, _, _ in
                entered.finish()
                try? await Task.sleep(for: .seconds(5))
                #expect(Task.isCancelled)
                return true
            }
        }
        for await _ in approving {}
        let stopped = try #require(connection?.stopped.stream)
        for await _ in stopped {} // The client must close the request even while approval waits.
        task.cancel()
        #expect(await task.value == false)
        #expect(fixture.reason == "Cancelled.")
        #expect(fixture.calls == [.typeText("test")])
        #expect(fixture.actions.isEmpty)
    }

    @Test func disallowedToolsLeaveHistoryAndTimingUntouched() async throws {
        for streaming in [true, false] {
            let fixture = Fixture([])
            fixture.settings.streaming = streaming
            fixture.settings.allowedTools = []
            let planner = try planner(fixture.settings, onEvent: { event in
                if case .firstToolDispatch = event { Issue.record("Disallowed tool counted as dispatched") }
            }) { stub in
                let body = stub.body
                #expect(body["tool_choice"] as? String == "required")
                #expect((body["messages"] as? [[String: Any]])?.count == 2)
                stub.start(type: streaming ? "text/event-stream" : "application/json")
                stub.send(streaming ? list + finish : json)
                stub.end()
            }
            #expect(await fixture.run(planner: planner) == false)
            #expect(fixture.reason == AgentError.invalidCall.localizedDescription)
            await #expect(throws: AgentError.invalidCall) { try await planner.next() }
            #expect(fixture.actions.isEmpty)
        }
    }

    @Test func dispatchTimingExcludesApprovalWait() async throws {
        var dispatch: Duration?
        let planner = try planner(onEvent: { event in
            if case .firstToolDispatch(let elapsed, _) = event { dispatch = elapsed }
        }) { stub in
            stub.start()
            stub.send(sensitive + finish)
        }
        let fixture = Fixture([])
        let start = ContinuousClock.now
        var beforeApproval = Duration.zero
        let success = await fixture.run(planner: planner) { _, _, _ in
            beforeApproval = start.duration(to: .now)
            #expect(dispatch != nil)
            try? await Task.sleep(for: .milliseconds(100))
            return false
        }
        let elapsed = try #require(dispatch)
        #expect(!success && fixture.reason == "Approval declined.")
        #expect(elapsed > .zero && elapsed <= beforeApproval)
        #expect(start.duration(to: .now) - elapsed >= .milliseconds(100))
    }

    @Test func allSettingsRoundTrip() throws {
        var settings = Settings()
        settings.baseURL = "https://example.org/v1"
        settings.model = "other-model"
        settings.instructions = "Check app status."
        settings.maxSteps = 5
        settings.timeoutSeconds = 75
        settings.vision = true
        settings.streaming = false
        settings.allowedTools = ["list_apps", "screenshot"]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
    }

    @Test func streamingDefaultsOnForExistingPreferencesAndCanBeDisabled() async throws {
        var settings = Settings()
        settings.instructions = "custom"
        let old = Data(#"{"baseURL":"http://127.0.0.1:18642/v1","model":"Qwen3-1.7B-Q4_K_M","instructions":"custom","maxSteps":16,"timeoutSeconds":120,"vision":false}"#.utf8)
        let decoded = try JSONDecoder().decode(Settings.self, from: old)
        settings.streaming = true
        #expect(decoded == settings)
        let interim = Data(old.dropLast()) + Data(#","stream":false}"#.utf8)
        #expect(try !JSONDecoder().decode(Settings.self, from: interim).streaming)
        settings.streaming = false
        let saved = try JSONEncoder().encode(settings)
        #expect(try !JSONDecoder().decode(Settings.self, from: saved).streaming)
        let planner = try planner(settings) { stub in
            let body = stub.body
            #expect(body["stream"] == nil)
            #expect(body["parallel_tool_calls"] as? Bool == false)
            stub.start(type: "application/json")
            stub.send(json)
            stub.end()
        }
        #expect(try await planner.next() == .listApps)
    }

    @Test func timesOnlyTheFirstDispatchInBothModes() async throws {
        for streaming in [true, false] {
            var settings = Settings()
            settings.streaming = streaming
            var timings = [Duration]()
            let planner = try planner(settings, onEvent: { event in
                if case .firstToolDispatch(let elapsed, let streamed) = event {
                    #expect(streamed == streaming)
                    timings.append(elapsed)
                }
            }) { stub in
                stub.start(type: streaming ? "text/event-stream" : "application/json")
                stub.send(streaming ? list + finish : json)
                stub.end()
            }
            #expect(try await planner.next() == .listApps)
            #expect(timings.count == 1)
            #expect(try #require(timings.first) > .zero)
            planner.observe(ActionResult("ok"))
            #expect(try await planner.next() == .listApps)
            #expect(timings.count == 1)
        }
    }

    @Test func providerFailuresGiveSafeGuidanceWithoutRetrying() async throws {
        let key = "fixture-api-key"
        for streaming in [true, false] {
            for (status, guidance) in [(401, "Check the API key"), (429, "Wait before retrying")] {
                var settings = Settings()
                settings.streaming = streaming
                var requests = 0
                let planner = try planner(settings, apiKey: key) { stub in
                    requests += 1
                    #expect(stub.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
                    stub.start(status, type: "application/json")
                    stub.send("private-response: streaming is unsupported. Authorization: Bearer \(key)")
                    stub.end()
                }
                let run = Fixture([])
                #expect(await !run.run(planner: planner))
                #expect(requests == 1)
                #expect(run.actions.isEmpty && run.calls.isEmpty)
                #expect(run.reason.contains("HTTP \(status)"))
                #expect(run.reason.contains(guidance))
                for sensitive in ["private-response", "streaming is unsupported", "Authorization", "Bearer", key] {
                    #expect(!run.reason.contains(sensitive))
                }
            }
        }
    }

    @Test func correctionsAndFailuresKeepThinkingOffAndPrivateDeltasOutOfHistory() async throws {
        for (base, model, field) in [
            ("https://api.deepseek.com", "deepseek-flash", "thinking"),
            ("https://openrouter.ai/api/v1", "deepseek/deepseek-v4.1-flash-1214", "reasoning")
        ] {
            var settings = Settings()
            settings.baseURL = base
            settings.model = model
            var visible = ""
            var requests = 0
            let chat = try planner(settings, onEvent: { if case .assistantText(let text) = $0 { visible += text } }) { stub in
                let body = stub.body
                #expect(body[field] != nil)
                #expect(!String(describing: body).contains("private reasoning"))
                requests += 1
                stub.start()
                stub.send(#"data: {"choices":[{"delta":{"role":"assistant","reasoning_content":"private reasoning","content":null}}]}"# + "\n\n")
                stub.send(list + finish)
                stub.end()
            }
            for _ in 0..<2 {
                #expect(try await chat.next() == .listApps)
                chat.observe(ActionResult("No change", failed: true))
            }
            #expect(try await chat.next() == .listApps)
            chat.observe(ActionResult("Finder"))
            #expect(chat.correct("That was the wrong window. Check again."))
            #expect(try await chat.next() == .listApps)
            #expect(visible.isEmpty && requests == 4)
        }
    }

    @Test func rejectedThinkingControlIsRemovedOncePerRunInBothTransports() async throws {
        for streaming in [true, false] {
            for (base, model, field) in [
                ("https://api.deepseek.com", "deepseek-flash", "thinking"),
                ("https://openrouter.ai/api/v1", "deepseek/deepseek-v4.1-flash-1214", "reasoning")
            ] {
                var settings = Settings()
                settings.baseURL = base
                settings.model = model
                settings.streaming = streaming
                var requests = [[String: Any]]()
                let chat = try planner(settings) { stub in
                    requests.append(stub.body)
                    if requests.count == 1 {
                        stub.start(400, type: "application/json")
                        let parameter = field == "thinking" ? "THINKING.type" : "REASONING.enabled"
                        stub.send(#"{"error":{"message":"Unsupported parameter: '\#(parameter)'"}}"#)
                    } else {
                        stub.start(type: streaming ? "text/event-stream" : "application/json")
                        stub.send(streaming ? list + finish : json)
                    }
                    stub.end()
                }
                #expect(try await chat.next() == .listApps)
                chat.observe(ActionResult("Finder"))
                #expect(try await chat.next() == .listApps)
                try #require(requests.count == 3)
                var original = requests[0]
                let removed = original.removeValue(forKey: field)
                #expect(removed != nil)
                #expect(try ChatTransport.encode(original) == ChatTransport.encode(requests[1]))
                #expect(requests[2][field] == nil)
                #expect(requests.allSatisfy { ($0["stream"] as? Bool == true) == streaming })
                let fresh = try ChatPlanner(goal: "test", settings: settings, apiKey: "")
                #expect(try fresh.requestBody(liveImage: nil)[field] != nil)
            }
        }
    }

    @Test func thinkingFallbackIsBoundedAndOnlyForRelevantRejections() async throws {
        for streaming in [true, false] {
            for (base, status, message, attempts) in [
                ("https://api.deepseek.com", 400, "Thinking is unsupported", 2),
                ("https://api.deepseek.com", 400, "Missing reasoning_content in assistant history", 1),
                ("https://api.deepseek.com", 400, "context length exceeded", 1),
                ("https://api.deepseek.com", 400, String(repeating: "x", count: 8192) + " thinking", 1),
                ("https://api.deepseek.com", 429, "Thinking quota exceeded", 1),
                ("http://localhost:11434/v1", 400, "Thinking is unsupported", 1)
            ] {
                var settings = Settings()
                settings.baseURL = base
                settings.model = "deepseek-flash"
                settings.streaming = streaming
                var requests = 0
                let chat = try planner(settings) { stub in
                    requests += 1
                    stub.start(status, type: "application/json")
                    stub.send(message)
                    stub.end()
                }
                await #expect(throws: AgentError.http(status)) { try await chat.next() }
                #expect(requests == attempts)
            }
        }
    }

    @Test func streamAndThinkingRejectionsAreIndependent() async throws {
        var settings = Settings()
        settings.baseURL = "https://api.deepseek.com"
        settings.model = "deepseek-flash"
        for first in ["stream", "thinking"] {
            let second = first == "stream" ? "thinking" : "stream"
            var requests = 0
            let chat = try planner(settings) { stub in
                requests += 1
                let body = stub.body
                #expect((body[first] != nil) == (requests == 1))
                #expect((body[second] != nil) == (requests <= 2))
                if requests <= 2 {
                    stub.start(400, type: "application/json")
                    stub.send("Unsupported parameter: " + (requests == 1 ? first : second))
                } else {
                    stub.start(type: "application/json")
                    stub.send(json)
                }
                stub.end()
            }
            #expect(try await chat.next() == .listApps)
            #expect(requests == 3)
        }
    }

    @Test func unrelatedBadRequestsDoNotDisableStreaming() async throws {
        for (first, message, retry) in [
            (true, "context length exceeded", false),
            (true, "context length exceeded for streaming request", false),
            (false, "stream quota exceeded", false),
            (true, "This model does not support streaming", true),
            (false, "upstream context length exceeded", false),
            (false, "", false),
            (false, "Streaming is unsupported", true)
        ] {
            var modes = [Bool]()
            let planner = try planner { stub in
                let streaming = stub.body["stream"] as? Bool == true
                modes.append(streaming)
                if !first && modes.count == 1 {
                    stub.start()
                    stub.send(list + finish)
                } else if streaming {
                    stub.start(400, type: "application/json")
                    stub.send(message)
                } else {
                    stub.start(type: "application/json")
                    stub.send(json)
                }
                stub.end()
            }
            if !first {
                #expect(try await planner.next() == .listApps)
                planner.observe(ActionResult("ok"))
            }
            if retry {
                #expect(try await planner.next() == .listApps)
            } else {
                await #expect(throws: AgentError.http(400)) { try await planner.next() }
            }
            #expect(modes == (first ? [] : [true]) + (retry ? [true, false] : [true]))
        }
    }

    @Test func fallsBackOnceAndRemembersForSubsequentRequests() async throws {
        for reject in [true, false] {
            var requests = 0
            var modes = [Bool]()
            var settings = Settings()
            settings.instructions = Fake.openAI
            let planner = try planner(settings, onEvent: { event in
                if case .firstToolDispatch(_, let streamed) = event { modes.append(streamed) }
            }) { stub in
                requests += 1
                let body = stub.body
                #expect(!String(describing: body).contains(Fake.openAI))
                #expect((body["stream"] as? Bool ?? false) == (requests == 1))
                if requests == (reject ? 3 : 2) {
                    let messages = body["messages"] as? [[String: Any]]
                    #expect(messages?.last?["tool_call_id"] as? String == "a")
                }
                if reject && requests == 1 {
                    stub.start(400, type: "application/json")
                } else {
                    stub.start(type: "application/json")
                    stub.send(json)
                }
                stub.end()
            }
            #expect(try await planner.next() == .listApps)
            planner.observe(ActionResult("ok"))
            #expect(try await planner.next() == .listApps)
            #expect(requests == (reject ? 3 : 2))
            #expect(modes == [false])
        }
    }
}
