import Foundation
import Testing
@testable import TandemCore

private final class DecisionStub: URLProtocol, @unchecked Sendable {
    @MainActor static var respond: (DecisionStub) -> Void = { _ in Issue.record("Unexpected request") }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Task { @MainActor in Self.respond(self) } }
    override func stopLoading() {}

    func reply(status: Int, body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func answer(_ choice: String, probability: Double = 0.97) -> String {
    #"{"answers":{"command":{"choice":"\#(choice)","probabilities":{"\#(choice)":\#(probability)}}}}"#
}

@Suite(.serialized) @MainActor
final class DecisionRouterTests {
    private var requests = [URLRequest]()
    private var providerLookups = 0
    private var providerKey: String? = ""
    private var settings = Settings()
    private var response = answer("copy")
    private var status = 200
    private var error: URLError.Code?
    private var onDecision: (() -> Void)?
    private var window: AXLiveCache.Snapshot?
    private lazy var local = LocalCommandRouter(resolveApp: { $0 == "notes" ? "Notes" : nil },
                                                frontWindow: { [unowned self] in self.window })

    private func prepare(_ goal: String = "copy that", key: String? = "fake-key", localGoal: String? = nil) async throws -> (any Planner, any Executor) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DecisionStub.self]
        let decision = DecisionRouter(apiKey: key, session: URLSession(configuration: config))
        DecisionStub.respond = { [self] stub in
            requests.append(stub.request)
            onDecision?()
            if let error { stub.client?.urlProtocol(stub, didFailWithError: URLError(error)) }
            else { stub.reply(status: status, body: response) }
        }
        defer { DecisionStub.respond = { _ in Issue.record("Unexpected request") } }
        return try await Agent.prepare(goal: goal, settings: settings, providerKey: {
            self.providerLookups += 1
            return self.providerKey
        }, context: [ConversationTurn(request: "earlier", report: "private report")],
           highlight: { _, _ in }, onEvent: { _ in }, local: local, decision: decision, localGoal: localGoal, choose: { _ in nil })
    }

    @Test func bothLocalRoutesWinWithoutNetworkOrProvider() async throws {
        providerKey = nil
        let (launch, _) = try await prepare("open my calendar")
        let (keys, _) = try await prepare("copy")
        #expect(try await launch.next() == .openApp("Calendar"))
        #expect(try await keys.next() == .keyCombo("cmd+c"))
        #expect(requests.isEmpty)
        #expect(providerLookups == 0)
    }

    @Test func sendsOnlyRedactedGoalAndRunsOneLocalAction() async throws {
        providerKey = nil
        response = answer("scroll_down_far", probability: 0.8)
        settings.instructions = "private instructions"
        let goal = "move way down sk-" + String(repeating: "x", count: 25)
        let (planner, _) = try await prepare(goal)
        #expect(planner is LocalFastPathPlanner)
        let fixture = Fixture([])
        var completion = ""
        let ok = await AgentLoop.run(planner: planner, executor: fixture, settings: settings, onEvent: {
            if case .finished(let message) = $0 { completion = message }
        }, confirm: { _, _, _ in false })
        #expect(ok)
        #expect(completion.contains("Gemini Decision 2"))
        #expect(fixture.actions == [.scroll(direction: .down, amount: 15)])
        #expect(requests.count == 1)
        #expect(providerLookups == 0)
        let request = try #require(requests.first)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/decisions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "fake-key")
        #expect(request.timeoutInterval == 1)
        let json: Any
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            json = try JSONSerialization.jsonObject(with: stream)
        } else {
            json = try JSONSerialization.jsonObject(with: #require(request.httpBody))
        }
        let body = try #require(json as? [String: Any])
        #expect(Set(body.keys) == ["model", "input", "questions"])
        #expect(body["model"] as? String == "gemini-decision-2")
        #expect(body["input"] as? String == "move way down [REDACTED_API_KEY]")
        let questions = try #require(body["questions"] as? [String: [String: Any]])
        let question = try #require(questions["command"])
        #expect(question["type"] as? String == "choice")
        let criteria = try #require(question["criteria"] as? [String: String])
        #expect(["copy", "scroll_down_far", "press", "open_app", "none"].allSatisfy { criteria[$0] != nil })
    }

    @Test func shortcutRequiresApprovalAndCannotRunAfterDeclineOrTargetChange() async throws {
        providerKey = nil
        let (planner, _) = try await prepare()
        let fixture = Fixture([])
        var prompts = [String]()
        let ok = await fixture.run(planner: planner) { _, reason, _ in
            prompts.append(reason)
            return false
        }
        #expect(!ok)
        #expect(prompts == ["Confirm shortcut in Delete"])
        #expect(fixture.reason == "Approval declined.")
        #expect(fixture.actions.isEmpty)
        #expect(requests.count == 1)
        let (second, _) = try await prepare()
        let changed = await fixture.run(planner: second) { _, _, _ in
            fixture.target = "Other window"
            return true
        }
        #expect(!changed)
        #expect(fixture.reason == "Target changed during approval.")
        #expect(fixture.actions.isEmpty)
        #expect(requests.count == 2)
    }

    @Test func screenSpellingOnlyReachesLocalRoutingOrLoopback() async throws {
        settings.baseURL = "https://example.org/v1"
        window = snapshot([UIAttributes(role: "AXButton", title: "GitHub")])
        let (press, _) = try await prepare("click get hub", localGoal: "click GitHub")
        #expect(try await press.next() == .press("e2"))
        for remote in [true, false] {
            if !remote { settings.baseURL = "http://127.0.0.1:8080/v1" }
            let (planner, _) = try await prepare("ask kaitlin", localGoal: "ask Katelyn")
            let chat = try #require(planner as? ChatPlanner)
            let messages = try #require(chat.requestBody(liveImage: nil)["messages"] as? [[String: Any]])
            let content = try #require(messages.last?["content"] as? String)
            #expect(content.contains(remote ? "ask kaitlin" : "ask Katelyn"))
            if remote { #expect(!content.contains("Katelyn")) }
        }
        #expect(requests.isEmpty)
    }

    @Test func aRequestedPaneAndDistanceCannotBecomeAGenericWheelCommand() async throws {
        response = answer("scroll_down")
        for text in ["Scroll the Messages pane down seven lines", "Keep scrolling the message pane",
                     "Two scrolls down in Messages", "Page down", "Move down 7 lines", "Move up three lines"] {
            let (planner, _) = try await prepare(text)
            #expect(planner is ChatPlanner, "\(text)")
        }
        #expect(requests.isEmpty)
    }

    @Test func targetsMustResolveLocallyAndBePermitted() async throws {
        response = answer("open_app")
        let (launch, _) = try await prepare("focus Notes")
        #expect(try await launch.next() == .openApp("Notes"))
        #expect(try await prepare("focus Missing").0 is ChatPlanner)
        response = answer("press")
        let button = UIAttributes(role: "AXButton", title: "Export")
        // The first local lookup misses. The label appears while DecisionRouter responds.
        let count = requests.count
        onDecision = { [unowned self] in self.window = snapshot([button]) }
        let (press, _) = try await prepare("tap the Export button")
        #expect(try await press.next() == .press("e2"))
        #expect(requests.count == count + 1)
        onDecision = nil
        window = snapshot([button, button])
        await #expect(throws: CancellationError.self) { _ = try await prepare("tap Export") }
        settings.allowedTools = ["scroll"]
        response = answer("copy")
        #expect(try await prepare().0 is ChatPlanner)
    }

    @Test func restrictedTargetsSkipImpossibleDecisionsButAllowResolvableOnes() async throws {
        for (tools, goal) in [(["open_app"], "copy that"), (["press"], "focus Notes"),
                              (["open_app", "press", "wait"], "summarize this")] {
            settings.allowedTools = Set(tools)
            #expect(try await prepare(goal).0 is ChatPlanner)
        }
        #expect(requests.isEmpty)
        #expect(providerLookups == 3)

        settings.allowedTools = ["open_app"]
        response = answer("open_app")
        let (launch, _) = try await prepare("could you focus the Notes app")
        #expect(try await launch.next() == .openApp("Notes"))
        settings.allowedTools = ["press"]
        response = answer("press")
        onDecision = { [unowned self] in self.window = snapshot([UIAttributes(role: "AXButton", title: "Save")]) }
        let (press, _) = try await prepare("tap the Save button")
        #expect(try await press.next() == .press("e2"))
        #expect(requests.count == 2)
        #expect(providerLookups == 3)
    }

    @Test func unconfiguredAndUnsafeRequestsSkipDecision() async throws {
        for key: String? in [nil, "", "  "] {
            #expect(try await prepare(key: key).0 is ChatPlanner)
        }
        for goal in ["please don’t copy that", "do not copy", "never copy", "copy and paste",
                     "copy then paste", "copy, paste", "copy; paste"] {
            #expect(try await prepare(goal).0 is ChatPlanner)
        }
        settings.allowedTools = ["list_apps", "wait"]
        #expect(try await prepare().0 is ChatPlanner)
        #expect(requests.isEmpty)
    }

    @Test func missesAndFailuresUseTheOriginalProviderPath() async throws {
        for body in [answer("copy", probability: 0.79), answer("copy", probability: 1.1), answer("none"),
                     answer("open Safari"), #"{"answers":{"command":{"choice":"copy","probabilities":{"paste":1}}}}"#,
                     "invalid JSON"] {
            response = body
            #expect(try await prepare().0 is ChatPlanner)
        }
        response = answer("copy")
        status = 503
        #expect(try await prepare().0 is ChatPlanner)
        status = 200
        for code in [URLError.timedOut, .notConnectedToInternet] {
            error = code
            #expect(try await prepare().0 is ChatPlanner)
        }
        providerKey = nil
        await #expect(throws: AgentError.providerSetup) { _ = try await prepare() }
        #expect(requests.count == 10)
        #expect(providerLookups == requests.count)
    }
}
