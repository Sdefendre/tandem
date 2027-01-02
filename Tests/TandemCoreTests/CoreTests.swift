import Foundation
import Testing
@testable import TandemCore

struct CoreTests {
    @Test @MainActor func localLaunchRouterAcceptsOnlySimpleCommonAppRequests() {
        #expect(LocalLaunchRouter.action(for: "Can you open my calendar,") == .openApp("Calendar"))
        #expect(LocalLaunchRouter.action(for: "Open my Calendar,") == .openApp("Calendar"))
        #expect(LocalLaunchRouter.action(for: "LAUNCH the system settings?") == .openApp("System Settings"))
        for request in ["Can you please open my Calendar?", "Tandem, bring up my calendar app.",
                        "Pull up Calendar, please!", "Switch to   Calendar"] {
            #expect(LocalLaunchRouter.action(for: request) == .openApp("Calendar"))
        }
        #expect(LocalLaunchRouter.action(for: "open up Calendar") == .openApp("Calendar"))
        #expect(LocalLaunchRouter.action(for: "open Voice Memos") == .openApp("Voice Memos"))
        // A typographic ellipsis is punctuation, not part of an app name. Voice input and
        // macOS text replacement both produce it, and it used to hide the local shortcut.
        for request in ["Open Safari\u{2026}", "open safari\u{2026}", "Open Safari \u{2026}"] {
            #expect(LocalLaunchRouter.action(for: request) == .openApp("Safari"))
        }
        #expect(Agent.handlesLocally("Open Calendar", settings: Settings()))
        var restricted = Settings()
        restricted.allowedTools = ["get_ui_tree"]
        #expect(!Agent.handlesLocally("Open Calendar", settings: restricted))
        #expect(LocalLaunchRouter.action(for: "start TextEdit.") == .openApp("TextEdit"))
        for request in ["open Calendar and Mail", "open /Applications/Calendar.app", "open https://example.com", "open Calendar tomorrow", "can you please open my Calendar and make an event", "open unknown app"] {
            #expect(LocalLaunchRouter.action(for: request) == nil)
        }
    }

    @Test @MainActor func voiceMemosResolvesItsInstalledBundleWithoutLaunching() throws {
        let url = try #require(MacExecutor.applicationURL(named: "Voice Memos"))
        #expect(Bundle(url: url)?.bundleIdentifier == "com.apple.VoiceMemos")
    }

    @Test func conversationTurnClipsEachFieldAtACharacterBoundary() {
        let request = String(repeating: "a", count: 3_999) + "👩🏽‍💻"
        let report = String(repeating: "b", count: 4_000)
        let turn = ConversationTurn(request: request + "x", report: report + "y")
        #expect(turn.request == request)
        #expect(turn.report == report)
    }

    @Test func conversationContextIsBoundedAndProviderScoped() throws {
        let settings = Settings()
        let scope = try #require(ConversationScope(settings: settings))
        #expect(scope.model == settings.model)
        #expect(scope.provider == "http://127.0.0.1:18642/v1")
        let turns = (0..<12).map { ConversationTurn(request: "request \($0)", report: "report \($0)") }
        let bounded = ConversationContext.bounded(turns)
        #expect(bounded.count == ConversationContext.maximumTurns)
        #expect(bounded.first?.request == "request 4")
        #expect(bounded.last?.report == "report 11")

        var otherProvider = settings
        otherProvider.baseURL = "https://example.org/v1"
        otherProvider.model = "other-model"
        #expect(scope != ConversationScope(settings: otherProvider))

        let oversized = (0..<4).map { _ in ConversationTurn(request: String(repeating: "r", count: 800), report: String(repeating: "s", count: 800)) }
        let capped = ConversationContext.bounded(oversized)
        #expect(capped.count == 1)
        #expect(capped.map { $0.request.count + $0.report.count }.reduce(0, +) <= ConversationContext.maximumCharacters)
    }

    @Test func longLatestReportIsShortenedInsteadOfDroppingTheConversation() throws {
        let stale = ConversationTurn(request: "stale", report: "old")
        let long = ConversationTurn(request: "Summarize this", report: "Start " + String(repeating: "x", count: 3_000))
        let kept = ConversationContext.bounded([stale, long])
        let turn = try #require(kept.first)
        #expect(kept.count == 1)
        #expect(turn.request == long.request)
        #expect(turn.report.hasPrefix("Start x") && turn.report.hasSuffix("…"))
        #expect(turn.request.count + turn.report.count == ConversationContext.maximumCharacters)
        // Only the newest turn is shortened. Older turns stay complete or are left out.
        let recent = ConversationTurn(request: "next", report: "short")
        #expect(ConversationContext.bounded([long, recent]) == [recent])
        #expect(ConversationContext.bounded(kept) == kept)
        // A key straddling the cut must not leave a fragment too short to recognize.
        let secret = "ghp_" + String(repeating: "A", count: 36)
        let split = ConversationTurn(request: "ab", report: String(repeating: "x ", count: 1_239) + secret + String(repeating: " y", count: 200))
        let safe = try #require(ConversationContext.bounded([split]).first)
        #expect(!safe.report.contains("ghp_"))
        // Nor may the stored turn's own limit. Masking an earlier secret can pull that fragment into view.
        let pem = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "k", count: 2_000) + "\n-----END PRIVATE KEY-----\n"
        let clipped = pem + String(repeating: "x ", count: (3_990 - pem.count) / 2) + secret
        let masked = try #require(ConversationContext.bounded([ConversationTurn(request: "ab", report: clipped)]).first)
        #expect(!masked.report.contains("ghp_") && masked.report.contains("x x"))
    }

    @Test @MainActor func guideKeepsActionHistorySeparate() throws {
        var settings = Settings()
        let act = try #require(ConversationScope(settings: settings))
        let question = try ChatPlanner(goal: "Is Finder open?", settings: settings, apiKey: "")
        #expect(!question.requiresObservedAction)
        let action = try ChatPlanner(goal: "Could you please create a note?", settings: settings, apiKey: "")
        #expect(action.requiresObservedAction)
        settings.allowedTools = ["highlight", "get_ui_tree", "list_apps"]
        #expect(act != ConversationScope(settings: settings))
        let guide = try ChatPlanner(goal: "Open the menu", settings: settings, apiKey: "")
        #expect(!guide.requiresObservedAction)
        let recent = ConversationTurn(request: String(repeating: "b", count: 2600), report: "new")
        #expect(ConversationContext.bounded([ConversationTurn(request: "a", report: "stale"), recent]).isEmpty)
    }

    @Test func testDangerousActionsRequireReview() {
        for label in ["Send", "Delete…", "Buy", "Pay", "Purchase", "Place order", "Empty Trash", "Checkout", "OK"] {
            #expect(Policy.reason(for: .press("e1"), context: label) != nil)
        }
        for script in ["delete folder", "send message", "quit saving no", "run script something"] {
            #expect(Policy.reason(for: .runAppleScript(script), context: "Finder") != nil)
        }
        for shortcut in ["cmd+delete", "command+backspace", "return", "CMD+SHIFT+D", "cmd+enter", "cmd+v"] {
            #expect(Policy.reason(for: .keyCombo(shortcut), context: "Mail") != nil)
        }
        for action: Action in [.openURL("https://example.org"), .clickAt(x: 1, y: 2), .setValue(id: "e1", value: ""),
                               .typeText("Hello\n"), .screenshot] {
            #expect(Policy.reason(for: action, context: "TextEdit (21)") != nil)
        }
        #expect(Policy.reason(for: .getUITree, context: "Mail") != nil)
        #expect(Policy.reason(for: .typeText("notes"), context: "TextEdit (21)") != nil)
        #expect(Policy.reason(for: .keyCombo("cmd+n"), context: "TextEdit") == nil)
        #expect(Policy.reason(for: .highlight("e2"), context: "TextEdit") == nil)
    }

    @Test func testToolSchemasMatchDecoders() throws {
        let examples: [(String, String, Action)] = [
            ("open_folder", #"{"folder":"Downloads"}"#, .openFolder("Downloads")),
            ("open_url", #"{"url":"https://example.org"}"#, .openURL("https://example.org")),
            ("create_note", #"{"text":"draft"}"#, .createNote("draft")),
            ("list_apps", "{}", .listApps),
            ("open_app", #"{"name":"Finder"}"#, .openApp("Finder")),
            ("get_ui_tree", "{}", .getUITree),
            ("press", #"{"id":"e2"}"#, .press("e2")),
            ("set_value", #"{"id":"e2","value":"café"}"#, .setValue(id: "e2", value: "café")),
            ("type_text", #"{"text":"hi"}"#, .typeText("hi")),
            ("key_combo", #"{"keys":"cmd+n"}"#, .keyCombo("cmd+n")),
            ("click_at", #"{"x":16,"y":42}"#, .clickAt(x: 16, y: 42)),
            ("highlight", #"{"id":"e2"}"#, .highlight("e2")),
            ("annotate", #"{"marks":[{"kind":"circle","id":"e2"}]}"#, .annotate([.circle(id: "e2")])),
            ("clear_annotations", "{}", .clearAnnotations),
            ("scroll", #"{"direction":"down","amount":5}"#, .scroll(direction: .down, amount: 5)),
            ("scroll", #"{"direction":"left","amount":50,"id":"e15"}"#, .scroll(direction: .left, amount: 50, id: "e15")),
            ("screenshot", "{}", .screenshot),
            ("run_applescript", #"{"script":"return 2"}"#, .runAppleScript("return 2")),
            ("wait", #"{"milliseconds":50}"#, .wait(milliseconds: 50)),
            ("done", #"{"message":"ok"}"#, .done("ok"))
        ]
        #expect(Set(Tool.all.map(\.name)) == Set(examples.map { $0.0 }))
        #expect(JSONSerialization.isValidJSONObject(Tool.all.map(\.schema)))
        for (name, json, expected) in examples {
            #expect(try Tool.decode(name: name, arguments: json) == expected)
            #expect(expected.name == name)
        }
    }

    @Test func testInvalidCalls() {
        for (name, args) in [("unknown", "{}"), ("press", "{"), ("press", "{}"),
                             ("press", #"{"id":3}"#), ("get_ui_tree", #"{"extra":0}"#),
                             ("wait", #"{"milliseconds":true}"#), ("wait", #"{"milliseconds":-1}"#),
                             ("wait", #"{"milliseconds":5001}"#), ("click_at", #"{"x":1.5,"y":1}"#),
                             ("highlight", #"{"id":3}"#),
                             ("scroll", #"{"direction":"sideways","amount":5}"#),
                             ("scroll", #"{"direction":"up","amount":0}"#),
                             ("scroll", #"{"direction":"up","amount":1,"id":"e0"}"#),
                             ("scroll", #"{"direction":"up","amount":1,"id":null}"#),
                             ("scroll", #"{"direction":"up","amount":1,"id":"e1","x":2}"#),
                             ("scroll", #"{"direction":"up","amount":51,"id":"e1"}"#),
                             ("scroll", #"{"direction":"up","amount":51}"#)] {
            #expect(throws: (any Error).self) { try Tool.decode(name: name, arguments: args) }
        }
    }

    @Test func testEndpoints() throws {
        #expect(ProviderEndpoint("http://localhost:11434/v1/")?.completions.absoluteString == "http://localhost:11434/v1/chat/completions")
        let provider = try #require(ProviderEndpoint(" HTTPS://example.org/CaseSensitive/// "))
        #expect(provider.account == "https://example.org/CaseSensitive")
        #expect(provider.completions.absoluteString == provider.account + "/chat/completions")
        #expect(!provider.isLoopback)
        let local = try #require(ProviderEndpoint("HTTP://[::1]:1234/v1/"))
        #expect(local.isLoopback)
        #expect(local.account == "http://[::1]:1234/v1")
        for url in ["http://example.org", "http://[::2]/", "https://", "http://localhost.example.org", "https://user@example.org", "file:///tmp", "https://example.org/?q=x"] {
            #expect(ProviderEndpoint(url) == nil)
        }
    }

    @Test func testTreePrunesAndSerializes() {
        struct Node {
            let attributes: UIAttributes
            var children: [Node] = []
        }
        let leaf = Node(attributes: UIAttributes(role: "AXButton", title: "Save"))
        let root = Node(attributes: UIAttributes(role: "AXWindow", title: "Editor"), children: [
            Node(attributes: UIAttributes(role: "AXGroup"), children: [leaf]),
            Node(attributes: UIAttributes(role: "AXTextField", value: "private", secure: true), children: [leaf]),
            Node(attributes: UIAttributes(role: "AXStaticText", value: "a\nb"))
        ])
        let tree = UITree(root: root, attributes: \.attributes, children: { $0.children })
        #expect(tree.text == "[e1] AXWindow \"Editor\"\n  [e2] AXButton \"Save\"\n [e3] AXStaticText \"a\\nb\"")
        #expect(tree.elements["e2"]?.attributes.title == "Save")
        #expect(UITree(root: root, depthLimit: 0, attributes: \.attributes, children: { $0.children }).lines.count == 1)
        #expect(UITree(root: root, countLimit: 2, attributes: \.attributes, children: { $0.children }).lines.count == 1)
    }

    @Test func treeMarksOnlyLimitsThatOmitNodes() {
        let nodes = [
            UIAttributes(role: "AXWindow"),
            UIAttributes(role: "AXTextField", value: "private", secure: true),
            UIAttributes(role: "AXButton", title: "Save"),
            UIAttributes(role: "AXStaticText", title: "Ready")
        ]
        func tree(depth: Int = 2, count: Int = 4, children: Int = 2) -> UITree<Int> {
            UITree(root: 0, depthLimit: depth, countLimit: count, childLimit: children,
                   attributes: { nodes[$0] }, children: { [0: [1, 2], 2: [3]][$0] ?? [] })
        }

        // Exactly at all three limits, with no children left to visit.
        let complete = tree()
        #expect(!complete.incomplete)
        #expect(complete.text == "[e1] AXWindow\n [e2] AXButton \"Save\"\n  [e3] AXStaticText \"Ready\"")
        for cut in [tree(depth: 1), tree(count: 3)] {
            #expect(cut.incomplete)
            #expect(cut.text == "[UI tree truncated]\n[e1] AXWindow\n [e2] AXButton \"Save\"")
            #expect(cut.elements == ["e1": 0, "e2": 2])
            #expect(!cut.text.contains("private"))
        }
        #expect(tree(children: 1).text == "[UI tree truncated]\n[e1] AXWindow")
        #expect(tree(count: 0).text == "[UI tree truncated]")

        let unreadable = UITree(root: 0, attributes: { nodes[$0] }, children: { _ in nil })
        #expect(unreadable.incomplete)
        #expect(unreadable.text == "[e1] AXWindow")
    }
}

@Test @MainActor func temporaryNoteNeverReplacesAFile() throws {
    let directory = FileManager.default.temporaryDirectory
    let first = try WorkspaceActions.createNote("one", in: directory)
    defer { try? FileManager.default.removeItem(at: first) }
    let second = try WorkspaceActions.createNote("two", in: directory)
    defer { try? FileManager.default.removeItem(at: second) }
    #expect(first != second)
    #expect(try String(contentsOf: first, encoding: .utf8) == "one")
    #expect(try String(contentsOf: second, encoding: .utf8) == "two")
}

@Test @MainActor func completionTextCanFinishButNeverExecute() throws {
    let planner = try ChatPlanner(goal: "test", settings: Settings(), apiKey: "")
    let report = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"press Delete"}}]}"#.utf8)
    #expect(throws: AgentError.invalidResponse) { try planner.consume(report) }
    let call = #"{"type":"function","id":"1","function":{"name":"list_apps","arguments":"{}"}}"#
    func response(_ calls: String) -> Data {
        Data(#"{"choices":[{"message":{"role":"assistant","tool_calls":[\#(calls)]}}]}"#.utf8)
    }
    #expect(throws: AgentError.invalidResponse) { try planner.consume(response(call + "," + call)) }
    #expect(try planner.consume(response(call)) == .listApps)
    planner.observe(ActionResult("ok"))
    #expect(try planner.consume(report) == .done("press Delete"))
    let truncated = Data(#"{"choices":[{"finish_reason":"length","message":{"role":"assistant","content":"partial"}}]}"#.utf8)
    #expect(throws: AgentError.invalidResponse) { try planner.consume(truncated) }

    let wrapped = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"done\n<message>Note created successfully.</message>"}}]}"#.utf8)
    #expect(try planner.consume(wrapped) == .done("Note created successfully."))
}

@Test @MainActor func explicitRequestsNeedAnActionButInstructionalQuestionsDoNot() throws {
    let settings = Settings()
    #expect(try ChatPlanner(goal: "Create a temporary note.", settings: settings, apiKey: "").requiresObservedAction)
    #expect(!(try ChatPlanner(goal: "How do I create a temporary note?", settings: settings, apiKey: "").requiresObservedAction))
}

@Test func approvalShowsHiddenCharactersAndAllArguments() {
    let review = Action.setValue(id: "e1", value: "a\u{202E}b\u{200B}\t\r\nc").reviewText
    #expect(review.contains("e1"))
    #expect(review.contains("a⟨U+202E⟩b⟨U+200B⟩⇥␍⏎\nc"))
    #expect(!review.unicodeScalars.contains { $0.properties.generalCategory == .format })
    #expect(Action.reveal("a\u{1B}b") == "a⟨U+1B⟩b")
}

@Test func restoredReportsAreRedactedBeforeTruncation() throws {
    let report = String(repeating: "x ", count: 1244) + "ghp_" + String(repeating: "A", count: 36)
    let encoded = try JSONEncoder().encode(["request": "a", "report": report])
    let turn = try JSONDecoder().decode(ConversationTurn.self, from: encoded)
    #expect(turn == ConversationTurn(request: "a", report: report))
    #expect(!ConversationContext.bounded([turn])[0].report.contains("ghp_"))
}
