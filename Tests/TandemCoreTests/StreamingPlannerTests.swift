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

    // Only a completed result releases the next arguments. A planner that waits
    // for the end of the turn cannot advance this fixture.
    @Test func oneRequestRunsTwoActionsBeforeTheTerminalFrame() async throws {
        let fixture = Fixture([])
        var connection: Stub?
        var trace = [String]()
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                connection = stub
                trace.append("receive 0 + header 1")
                stub.send(list + #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"clear_annotations"}}]}}]}"# + "\n\n")
            } else {
                let messages = stub.body["messages"] as? [[String: Any]] ?? []
                let assistant = messages.dropLast(3).last
                let calls = assistant?["tool_calls"] as? [[String: Any]]
                #expect(calls?.compactMap { $0["id"] as? String } == ["a", "b", "c"])
                #expect(messages.suffix(3).compactMap { $0["tool_call_id"] as? String } == ["a", "b", "c"])
                stub.send(#"data: {"choices":[{"delta":{"content":"Complete."},"finish_reason":"stop"}]}"# + "\n\n")
                stub.end()
            }
        }
        let success = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: { event in
            guard case .result(let name, .ok, _) = event else { return }
            trace.append("executed " + name)
            switch name {
            case "list_apps":
                trace.append("receive 1 + header 2")
                connection?.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"{}"}},{"index":2,"id":"c","function":{"name":"wait"}}]}}]}"# + "\n\n")
            case "clear_annotations":
                trace.append("receive 2 + finish")
                connection?.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":2,"function":{"arguments":"{\"milliseconds\":1}"}}]}}]}"# + "\n\n" + finish)
            default: break
            }
        }, confirm: { _, _, _ in false })
        print("Stream trace:", trace.joined(separator: " → "))
        #expect(success && requests == 2)
        #expect(trace == ["receive 0 + header 1", "executed list_apps", "receive 1 + header 2",
                          "executed clear_annotations", "receive 2 + finish", "executed wait"])
        #expect(fixture.actions == [.listApps, .clearAnnotations, .wait(milliseconds: 1)])
    }

    private let pair = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"type_text","arguments":"{\"text\":\"Draft\"}"}},{"index":1,"id":"b","function":{"name":"list_apps","arguments":"{}"}}]}}]}"# + "\n\n"
    private let report = #"data: {"choices":[{"delta":{"content":"Complete."},"finish_reason":"stop"}]}"# + "\n\n"

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func approvalHoldsTheEntireSuffix(approve: Bool) async throws {
        let fixture = Fixture([])
        let review = AsyncStream<Void>.makeStream()
        let answer = AsyncStream<Void>.makeStream()
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            stub.start()
            stub.send(requests == 1 ? pair + finish : report)
            stub.end()
        }
        let task = Task {
            await fixture.run(planner: chat) { action, _, _ in
                #expect(action == .typeText("Draft"))
                review.continuation.finish()
                for await _ in answer.stream {}
                return approve
            }
        }
        for await _ in review.stream {}
        #expect(fixture.actions.isEmpty && fixture.calls == [.typeText("Draft")])
        answer.continuation.finish()
        #expect(await task.value == approve)
        #expect(requests == (approve ? 2 : 1))
        #expect(fixture.actions == (approve ? [.typeText("Draft"), .listApps] : []))
        #expect(fixture.statuses == (approve ? [.ok, .ok] : [.denied, .skipped]))
    }

    @Test(.timeLimit(.minutes(1))) func stopDuringStreamedReviewDiscardsEvenALateYes() async throws {
        let fixture = Fixture([])
        let review = AsyncStream<Void>.makeStream()
        let answer = AsyncStream<Void>.makeStream()
        var connection: Stub?
        let chat = try planner { stub in
            connection = stub
            stub.start()
            stub.send(pair)
        }
        let task = Task {
            await fixture.run(planner: chat) { _, _, _ in
                review.continuation.finish()
                for await _ in answer.stream {}
                return true
            }
        }
        for await _ in review.stream {}
        task.cancel()
        answer.continuation.finish()
        #expect(await task.value == false)
        let stopped = try #require(connection?.stopped.stream)
        for await _ in stopped {}
        #expect(fixture.actions.isEmpty)
        #expect(fixture.statuses == [.cancelled, .skipped])
        #expect(fixture.reason == "Cancelled.")
    }

    @Test(.timeLimit(.minutes(1))) func stopAfterFirstResultCancelsRemainderAndClosesStream() async throws {
        let fixture = Fixture([])
        let first = AsyncStream<Void>.makeStream()
        var connection: Stub?
        let chat = try planner { stub in
            connection = stub
            stub.start()
            stub.send(pair)
        }
        var events = [String]()
        let task = Task {
            await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: { event in
                if case .result(let tool, let status, _) = event {
                    events.append("\(tool) \(status.rawValue)")
                    if status == .ok { first.continuation.finish() }
                }
                if case .stopped = event { events.append("stop") }
            }, confirm: { _, _, _ in true })
        }
        for await _ in first.stream {}
        task.cancel()
        #expect(await task.value == false)
        let stopped = try #require(connection?.stopped.stream)
        for await _ in stopped {}
        #expect(events == ["type_text ok", "list_apps skipped", "stop"])
        #expect(fixture.actions == [.typeText("Draft")])
    }

    @Test func failureDiscardsTheSuffixButAllowsAFreshRequest() async throws {
        let fixture = Fixture([])
        fixture.failExecution = true
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                stub.send(pair + finish)
            } else {
                let messages = stub.body["messages"] as? [[String: Any]] ?? []
                #expect(messages.last?["tool_call_id"] as? String == "a")
                #expect((messages.last?["content"] as? String)?.hasPrefix("Failed:") == true)
                #expect((messages.dropLast().last?["tool_calls"] as? [Any])?.count == 1)
                stub.send(report)
            }
            stub.end()
        }
        #expect(await fixture.run(planner: chat) { _, _, _ in true })
        #expect(fixture.actions == [.typeText("Draft")])
        #expect(fixture.statuses == [.failed, .skipped])
        #expect(requests == 2)
    }

    @Test func correctionDuringStreamedReviewDropsAllOldCalls() async throws {
        let fixture = Fixture([])
        let corrections = Corrections()
        var requests = 0
        var events = [String]()
        let chat = try planner { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                stub.send(pair)
            } else {
                let messages = stub.body["messages"] as? [[String: Any]] ?? []
                #expect(messages.suffix(3).compactMap { $0["role"] as? String } == ["assistant", "tool", "user"])
                #expect((messages.last?["content"] as? String)?.contains("Never mind") == true)
                #expect((messages.dropLast().last?["content"] as? String)?.contains("not executed") == true)
                stub.send(report)
                stub.end()
            }
        }
        let ok = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), corrections: corrections,
            onEvent: { event in
                if case .result(let name, let status, _) = event { events.append("\(name) \(status.rawValue)") }
                if case .corrected(let text) = event { events.append(text) }
            }, confirm: { _, _, _ in
                corrections.add("Never mind")
                return false
            })
        #expect(ok && fixture.actions.isEmpty && requests == 2)
        #expect(events == ["type_text skipped", "list_apps skipped", "Never mind"])
    }

    @Test(.timeLimit(.minutes(1))) func stopInsideAnActionInterruptsItAndSkipsAlreadyParsedCalls() async throws {
        let fixture = Fixture([])
        let entered = AsyncStream<Void>.makeStream()
        let chat = try planner { stub in
            stub.start()
            stub.send(pair.replacingOccurrences(of: "type_text", with: "wait")
                .replacingOccurrences(of: #"\"text\":\"Draft\""#, with: #"\"milliseconds\":5000"#) + finish)
            stub.end()
        }
        let task = Task {
            await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: { event in
                if case .call(.wait) = event { entered.continuation.finish() }
                if case .result(_, let status, _) = event { fixture.statuses.append(status) }
            }, confirm: { _, _, _ in false })
        }
        for await _ in entered.stream {}
        #expect(fixture.actions == [.wait(milliseconds: 5000)])
        task.cancel()
        #expect(await task.value == false)
        #expect(fixture.statuses == [.interrupted, .skipped])
        #expect(fixture.actions.count == 1)
    }

    @Test func incompleteAndMalformedLastCallsNeverReachReview() async throws {
        for arguments in ["{", "{,}", "{}{}", #"{"text":42}"#] {
            let fixture = Fixture([])
            var connection: Stub?
            let chat = try planner { stub in
                connection = stub
                stub.start()
                stub.send(list + #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"type_text"}}]}}]}"# + "\n\n")
            }
            let result = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: { event in
                guard case .result(let name, let status, _) = event else { return }
                fixture.statuses.append(status)
                if name == "list_apps" {
                    let escaped = arguments.replacingOccurrences(of: #"""#, with: #"\""#)
                    connection?.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"\#(escaped)"}}]}}]}"# + "\n\n" + finish)
                    connection?.end()
                }
            }, confirm: { _, _, _ in Issue.record("Partial call reached review"); return false })
            #expect(!result)
            #expect(fixture.actions == [.listApps])
            #expect(fixture.statuses == [.ok, .skipped])
        }
    }

    @Test func finalMessageOnlyWorksForSSEAndJSON() async throws {
        let snapshot = #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"type":"function","id":"a","function":{"name":"list_apps","arguments":"{}"}},{"type":"function","id":"b","function":{"name":"clear_annotations","arguments":"{}"}}]}}]}"#
        for sse in [false, true] {
            let fixture = Fixture([])
            var requests = 0
            let chat = try planner { stub in
                requests += 1
                stub.start(type: sse ? "text/event-stream" : "application/json")
                if requests == 1 {
                    stub.send(sse ? "data: " + snapshot + "\n\n" : snapshot)
                } else {
                    stub.send(sse ? report : #"{"choices":[{"message":{"role":"assistant","content":"Complete."},"finish_reason":"stop"}]}"#)
                }
                stub.end()
            }
            #expect(await fixture.run(planner: chat))
            #expect(fixture.actions == [.listApps, .clearAnnotations])
            #expect(fixture.statuses == [.ok, .ok])
            #expect(requests == 2)
        }
    }

    @Test func secretsSplitAcrossArgumentsNeverReachTheTrailOrApproval() async throws {
        for key in ["", "PROVIDER_MARKER"] {
            let secret = key.isEmpty ? Fake.openAI : key
            let fixture = Fixture([])
            let split = secret.index(secret.startIndex, offsetBy: secret.count / 2)
            let chat = try planner(apiKey: key) { stub in
                stub.start()
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"type_text","arguments":"{\"text\":\"\#(secret[..<split])"}}]}}]}"# + "\n\n")
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\#(secret[split...])\"}"}},{"index":1,"id":"b","function":{"name":"list_apps","arguments":"{}"}}]}}]}"# + "\n\n" + finish)
                stub.end()
            }
            var trace = ""
            var skipped = [String]()
            let ok = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: {
                trace += String(describing: $0)
                if case .result(let name, .skipped, _) = $0 { skipped.append(name) }
            }, confirm: { _, _, _ in Issue.record("Secret reached approval"); return false })
            #expect(!ok && fixture.actions.isEmpty)
            #expect(!trace.contains(secret))
            #expect(skipped == ["type_text", "list_apps"])
            #expect(try !String(decoding: chat.body(), as: UTF8.self).contains(secret))
        }
    }

    @Test(arguments: ["get_ui_tree", "key_combo"])
    func staleTargetsWaitForAReplyThatSawTheNewState(first: String) async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        _ = try await executor.execute(.getUITree)
        let arguments = first == "get_ui_tree" ? "{}" : #"{\"keys\":\"tab\"}"#
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"\#(first)","arguments":"\#(arguments)"}},{"index":1,"id":"b","function":{"name":"press","arguments":"{\"id\":\"e3\"}"}},{"index":2,"id":"c","function":{"name":"clear_annotations","arguments":"{}"}}]}}]}"# + "\n\n" + finish)
            } else {
                let messages = stub.body["messages"] as? [[String: Any]] ?? []
                #expect(messages.last?["tool_call_id"] as? String == "b")
                #expect((messages.last?["content"] as? String)?.contains("not executed") == true)
                stub.send(report)
            }
            stub.end()
        }
        var results = [String]()
        var approvals = [Action]()
        let ok = await AgentLoop.run(planner: chat, executor: executor, settings: .init(), onEvent: {
            if case .result(let name, let status, _) = $0 { results.append("\(name) \(status.rawValue)") }
        }, confirm: { action, _, _ in approvals.append(action); return true })
        #expect(ok && requests == 2)
        #expect(results == ["\(first) ok", "press skipped", "clear_annotations skipped"])
        #expect(approvals == (first == "get_ui_tree" ? [.getUITree] : []))
        #expect(desktop.dispatched == (first == "key_combo" ? [.keyCombo("tab")] : []))
    }

    // Later calls in the same reply were planned for the proposed target.
    @Test(arguments: [true, false], [true, false])
    func overriddenTargetDiscardsTheRestOfTheReply(streaming: Bool, overrides: Bool) async throws {
        var settings = Settings()
        settings.streaming = streaming
        let desktop = FormDesktop()
        let reply = UIAttributes(role: "AXButton", title: "Reply")
        desktop.windows[1] = [reply, reply]
        let executor = MacExecutor(desktop: desktop)
        _ = try await executor.execute(.getUITree)
        executor.chooseTarget = { overrides ? $0.last?.id : $0.first?.id }
        var requests = 0
        let chat = try planner(settings) { stub in
            requests += 1
            do {
                if requests == 1 {
                    try send([call(0, "press", #"{"id":"e2"}"#), call(1, "key_combo", #"{"keys":"down"}"#)],
                             streaming: streaming, to: stub)
                } else {
                    let messages = stub.body["messages"] as? [[String: Any]] ?? []
                    #expect(messages.last?["tool_call_id"] as? String == (overrides ? "c0" : "c1"))
                    let observed = messages.last?["content"] as? String ?? ""
                    #expect(observed.contains("User selected e3 instead of e2") == overrides)
                    try send([call(0, "done", #"{"message":"Replied."}"#)], streaming: streaming, to: stub)
                }
            } catch { Issue.record(error) }
        }
        var results = [String]()
        let ok = await AgentLoop.run(planner: chat, executor: executor, settings: settings, onEvent: {
            if case .result(let name, let status, _) = $0 { results.append("\(name) \(status.rawValue)") }
        }, confirm: { _, _, _ in true })
        #expect(ok && requests == 2)
        #expect(desktop.dispatched == (overrides ? [.press("e3")] : [.press("e2"), .keyCombo("down")]))
        #expect(results == ["press ok", overrides ? "key_combo skipped" : "key_combo ok"])
    }

    @Test func stepLimitCountsEachCallAndReportsTheRemainderOnce() async throws {
        let fixture = Fixture([])
        fixture.settings.maxSteps = 1
        let chat = try planner(fixture.settings) { stub in
            stub.start()
            stub.send(pair + finish)
            stub.end()
        }
        #expect(await fixture.run(planner: chat) { _, _, _ in true } == false)
        #expect(fixture.reason == "Step limit reached.")
        #expect(fixture.actions == [.typeText("Draft")])
        #expect(fixture.statuses == [.ok, .skipped])
    }

    @Test func interleavingCannotMoveAHigherIndexAheadOfApproval() async throws {
        let fixture = Fixture([])
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            stub.start()
            if requests == 1 {
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"type_text","arguments":"{\"text\":\"Dra"}}]}}]}"# + "\n\n")
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"list_apps","arguments":"{}"}}]}}]}"# + "\n\n")
                stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ft\"}"}}]}}]}"# + "\n\n" + finish)
            } else { stub.send(report) }
            stub.end()
        }
        let ok = await fixture.run(planner: chat) { action, _, _ in
            #expect(fixture.actions.isEmpty && action == .typeText("Draft"))
            return true
        }
        #expect(ok)
        #expect(fixture.actions == [.typeText("Draft"), .listApps])
        #expect(fixture.statuses == [.ok, .ok])
    }

    @Test func dispatchesBeforeDoneOrEndOfConnection() async throws {
        let planner = try planner { stub in
            let body = stub.body
            #expect(body["stream"] as? Bool == true)
            #expect(body["parallel_tool_calls"] as? Bool == true)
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

    private func call(_ index: Int, _ name: String, _ arguments: String) -> [String: Any] {
        ["index": index, "id": "c\(index)", "type": "function", "function": ["name": name, "arguments": arguments]]
    }

    private func send(_ calls: [[String: Any]], streaming: Bool, to stub: Stub) throws {
        func text(_ object: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        stub.start(type: streaming ? "text/event-stream" : "application/json")
        if streaming {
            for call in calls { stub.send("data: " + (try text(["choices": [["delta": ["tool_calls": [call]]]]])) + "\n\n") }
            stub.send(finish)
        } else {
            stub.send(try text(["choices": [["finish_reason": "tool_calls",
                                             "message": ["role": "assistant", "tool_calls": calls]]]]))
        }
        stub.end()
    }

    // Small local models often send an action and its success report together.
    // The action still runs, but only a report made after its result can finish.
    @Test(arguments: [true, false], [true, false])
    func earlyReportAfterAnActionIsReplacedByAnObservedOne(streaming: Bool, fails: Bool) async throws {
        var settings = Settings()
        settings.streaming = streaming
        var requests = 0
        let chat = try planner(settings, goal: "Create a note") { stub in
            requests += 1
            do {
                if requests == 1 {
                    try send([call(0, "create_note", #"{"text":"Hi"}"#), call(1, "done", #"{"message":"Too early"}"#)],
                             streaming: streaming, to: stub)
                } else {
                    let messages = stub.body["messages"] as? [[String: Any]] ?? []
                    let calls = messages.dropLast().last?["tool_calls"] as? [[String: Any]]
                    #expect(calls?.compactMap { $0["id"] as? String } == ["c0"])
                    #expect(messages.last?["tool_call_id"] as? String == "c0")
                    #expect(!"\(messages)".contains("Too early"))
                    try send([call(0, "done", #"{"message":"Observed"}"#)], streaming: streaming, to: stub)
                }
            } catch { Issue.record(error) }
        }
        let fixture = Fixture([])
        fixture.failExecution = fails
        let finished = await fixture.run(planner: chat)
        #expect(finished == !fails && requests == 2)
        #expect(fixture.actions == [.createNote("Hi")])
        #expect(fixture.completion?.hasPrefix("Observed") == (fails ? nil : true))
    }

    @Test func earlyReportDoesNotInvalidateTheNextInspectedAction() async throws {
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            do {
                switch requests {
                case 1: try send([call(0, "get_ui_tree", "{}"), call(1, "done", #"{"message":"Early"}"#)], streaming: true, to: stub)
                case 2: try send([call(0, "press", #"{"id":"e1"}"#)], streaming: true, to: stub)
                default: try send([call(0, "done", #"{"message":"Pressed"}"#)], streaming: true, to: stub)
                }
            } catch { Issue.record(error) }
        }
        let fixture = Fixture([])
        #expect(await fixture.run(planner: chat) { _, _, _ in true })
        #expect(requests == 3 && fixture.actions == [.getUITree, .press("e1")])
    }

    @Test func unnamedEarlyReportDoesNotInvalidateTheNextInspectedAction() async throws {
        var connection: Stub?
        var requests = 0
        let chat = try planner { stub in
            requests += 1
            do {
                switch requests {
                case 1:
                    connection = stub
                    stub.start()
                    stub.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"get_ui_tree","arguments":"{}"}},{"index":1,"id":"b"}]}}]}"# + "\n\n")
                case 2: try send([call(0, "press", #"{"id":"e1"}"#)], streaming: true, to: stub)
                default: try send([call(0, "done", #"{"message":"Pressed"}"#)], streaming: true, to: stub)
                }
            } catch { Issue.record(error) }
        }
        let fixture = Fixture([])
        let finished = await AgentLoop.run(planner: chat, executor: fixture, settings: .init(), onEvent: { event in
            guard case .result("get_ui_tree", .ok, _) = event else { return }
            // Name the second call only after the inspection result is in.
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                connection?.send(#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"name":"done","arguments":"{\"message\":\"Early\"}"}}]}}]}"# + "\n\n" + finish)
            }
        }, confirm: { _, _, _ in true })
        #expect(finished && requests == 3)
        #expect(fixture.actions == [.getUITree, .press("e1")])
    }

    @Test(arguments: [true, false])
    func reportBeforeAnotherCallIsRejected(streaming: Bool) async throws {
        var settings = Settings()
        settings.streaming = streaming
        let done = #"{"message":"ok"}"#
        for calls in [[call(0, "done", done), call(1, "list_apps", "{}")],
                      [call(0, "done", done), call(1, "done", done)]] {
            let chat = try planner(settings) { stub in
                do { try send(calls, streaming: streaming, to: stub) } catch { Issue.record(error) }
            }
            let fixture = Fixture([])
            #expect(await fixture.run(planner: chat) == false)
            #expect(fixture.reason == AgentError.invalidResponse.localizedDescription)
            #expect(fixture.calls.isEmpty && fixture.actions.isEmpty)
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

    @Test func oversizedJSONIsRejectedBeforeEOF() async throws {
        for streaming in [false, true] {
            var settings = Settings()
            settings.streaming = streaming
            let chat = try planner(settings) { stub in
                stub.start(type: "application/json")
                stub.send(String(repeating: " ", count: ChatTransport.maximumResponseBytes + 1))
                // No EOF. The reader must stop on its own.
            }
            await #expect(throws: AgentError.invalidResponse) { try await chat.next() }
        }
    }

    @Test func thinkingFallbackIsBoundedAndOnlyForRelevantRejections() async throws {
        for streaming in [true, false] {
            for (base, status, message, attempts) in [
                ("https://api.deepseek.com", 400, "Thinking is unsupported", 2),
                ("https://api.deepseek.com", 400, "Missing reasoning_content in assistant history", 1),
                ("https://api.deepseek.com", 400, "context length exceeded", 1),
                ("https://api.deepseek.com", 400, "Context length exceeded including reasoning tokens", 1),
                ("https://api.deepseek.com", 400, "Context length exceeded including thinking tokens", 1),
                ("https://api.deepseek.com", 400, "Invalid parameter: thinking.type", 2),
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
