import Testing
@testable import TandemCore

struct IdaUXTests {
    @MainActor @Test func onlyPromptedChoicesNeedGeometryAndTheirLabelsStayMasked() {
        let label = Fake.openAI
        let button = UIAttributes(role: "AXButton", title: label)
        let matches = LocalCommandRouter.candidates(label, in: ["e11": button, "e2": button])
        #expect(matches.map(\.id) == ["e2", "e11"])
        var reads = [String]()
        let choices = LocalCommandRouter.choices(for: matches, app: "Demo") { id in
            reads.append(id)
            return id == "e2" ? .zero : nil
        }
        #expect(reads == ["e2", "e11"])
        #expect(choices.first?.hint.hasPrefix("x ") == true)
        #expect(choices.last?.hint == "Item 2")
        #expect(choices.allSatisfy { $0.label == "[REDACTED_API_KEY]" })
    }

    @Test func compactReviewKeepsEveryArgumentAndEscape() {
        let review = Action.setValue(id: "e7", value: "Project update").reviewText(compact: true)
        #expect(review == "action: set_value\nelement (2 characters): e7\nvalue (14 characters): Project update")
        let value = String(repeating: "word ", count: 120) + "end\t\u{200B}\nlast"
        let long = Action.typeText(value).reviewText(compact: true)
        #expect(long.contains(Action.reveal(value)))
        #expect(long.contains("end⇥⟨U+200B⟩⏎\nlast"))
        #expect(long.hasSuffix("focused control"))
    }

    @Test func repeatedSpellingLookupsKeepNumericComponentsAndAmbiguity() {
        let nearby = NearbySpelling("Task_01_2 Task_0_12 Run_3 Run3 Build_42")
        #expect(nearby.correct("task01_2") == "Task_01_2")
        #expect(nearby.correct("run3") == "run3")
        #expect(nearby.correct("task01_2 build42 task0_12") == "Task_01_2 Build_42 Task_0_12")
        #expect(nearby.correct("task012 run3 task1_2") == "task012 run3 task1_2")
    }

    @Test func preserveNumbersAndOrdinaryPhrases() {
        let nearby = NearbySpelling("sam2@example.com PR_1234 saveFile userID openWindow")
        for text in ["sam1@example.com", "PR_1235", "save file", "user id", "open window"] {
            #expect(nearby.correct(text) == text)
        }
        #expect(Action.press("e3").confirmTitle(control: "   ") == "Press e3")
        #expect(TargetChoice.number("number 2", count: 2) == 2)
        #expect(TargetChoice.number("2 please", count: 2) == 2)
    }

    @MainActor @Test func ordinalAndExactNamesAvoidRedundantChoices() async throws {
        let local = LocalCommandRouter(frontWindow: {
            snapshot(["Save", "Save As…", "Send", "Send", "Send Later"].map { UIAttributes(role: "AXButton", title: $0) })
        })
        #expect(await local.route("click save")?.action == .press("e2"))
        #expect(await local.route("click the second Send button")?.action == .press("e5"))
    }

    @MainActor @Test func changedWindowCannotReceiveLocalChoice() async throws {
        let button = UIAttributes(role: "AXButton", title: "Send")
        var current = snapshot([button, button])
        let local = LocalCommandRouter(frontWindow: { current })
        await #expect(throws: AgentError.windowChanged) {
            _ = try await local.route("press send", settings: Settings()) { _ in
                current = snapshot(pid: 77, [button, button])
                return "e3"
            }
        }
    }

    @MainActor @Test func noChooserFallsBackToPlanner() async throws {
        let button = UIAttributes(role: "AXButton", title: "Send")
        let local = LocalCommandRouter(frontWindow: { snapshot([button, button]) })
        let (planner, _) = try await Agent.prepare(goal: "press send", settings: Settings(), providerKey: { "" },
            context: [], highlight: { _, _ in }, onEvent: { _ in }, local: local, decision: DecisionRouter(apiKey: nil))
        #expect(planner is ChatPlanner)
    }

    @Test func ordinaryEnglishSurvivesSimilarLabels() {
        let nearby = NearbySpelling("Shoulder Shroud Letter Change Changes Replies Copied Verified Inbox Forward ForWards")
        #expect(nearby.correct("should latter changed") == "should latter changed")
        #expect(nearby.correct("she replied with two copies and verifies it in box for ward")
                == "she replied with two copies and verifies it in box for ward")
        #expect(NearbySpelling("Shold").correct("should") == "should")
    }

    @MainActor @Test func preserveLiteralPrefixesAndOrdinalButtonTitles() async {
        let local = LocalCommandRouter(frontWindow: {
            snapshot(["Project", "The Project", "On Project", "Save", "Save", "Save button", "Save button"]
                .map { UIAttributes(role: "AXButton", title: $0) })
        })
        #expect(await local.route("click The Project")?.action == .press("e3"))
        #expect(await local.route("press On Project")?.action == .press("e4"))
        #expect(await local.route("click the second Save button")?.action == .press("e8"))
    }

    @MainActor @Test func paddingCannotBecomeTheButtonTarget() async {
        let local = LocalCommandRouter(frontWindow: {
            snapshot(["The", "On", "On The", "Button", "The Save", "Save button"]
                .map { UIAttributes(role: "AXButton", title: $0) })
        })
        #expect(await local.route("click the button")?.action == .press("e5"))
        #expect(await local.route("click on button")?.action == .press("e5"))
        #expect(await local.route("click on the button")?.action == .press("e5"))
        #expect(await local.route("click the save button")?.action == .press("e7"))
        let missing = LocalCommandRouter(frontWindow: {
            snapshot([UIAttributes(role: "AXButton", title: "The")])
        })
        #expect(await missing.route("click the button") == nil)
    }

    @MainActor @Test func literalButtonSuffixWinsBeforeRoleFallback() async {
        let local = LocalCommandRouter(frontWindow: {
            snapshot([UIAttributes(role: "AXButton", title: "Save button"),
                      UIAttributes(role: "AXButton", title: "Save"),
                      UIAttributes(role: "AXButton", title: "Send")])
        })
        #expect(await local.route("click save button")?.action == .press("e2"))
        #expect(await local.route("tap the send button")?.action == .press("e4"))
    }

    @Test func actionTitlesKeepFullReview() {
        #expect(Action.typeText("Hello").confirmTitle == "Type")
        #expect(Action.press("e3").confirmTitle(control: "Send") == "Press Send")
        #expect(Action.keyCombo("return").confirmTitle == "Press Return")
        #expect(Action.openApp("Safari").confirmTitle == "Open Safari")
        #expect(Action.clickAt(x: 1, y: 2).confirmTitle == "Click")
        let action = Action.openApp("Notes\u{200B}")
        #expect(action.confirmTitle == "Open")
        #expect(action.reviewText.contains("Notes⟨U+200B⟩"))
    }

    @MainActor @Test func singleAndMissingTargetsDoNotPrompt() async throws {
        let local = LocalCommandRouter(frontWindow: { snapshot([UIAttributes(role: "AXButton", title: "Send")]) })
        let unexpected: ChooseTarget = { _ in Issue.record("Unexpected choice"); return nil }
        let one = try await local.route("press send", settings: Settings(), choose: unexpected)
        #expect(one?.action == .press("e2"))
        let none = try await local.route("click missing", settings: Settings(), choose: unexpected)
        #expect(none == nil)
    }

    @MainActor @Test func duplicateControlsRequireChoiceOrAbort() async throws {
        let button = UIAttributes(role: "AXButton", title: "Send")
        let local = LocalCommandRouter(frontWindow: { snapshot([button, button]) })
        let route = try await local.route("click Send", settings: Settings()) { choices in
            #expect(choices.map(\.id) == ["e2", "e3"])
            #expect(choices.map(\.label) == ["Send", "Send"])
            return choices.last?.id
        }
        #expect(route?.action == .press("e3"))
        do {
            _ = try await Agent.prepare(goal: "click Send", settings: Settings(),
                providerKey: { Issue.record("Unexpected fallback"); return nil }, context: [],
                highlight: { _, _ in }, onEvent: { _ in }, local: local, choose: { _ in nil })
            Issue.record("Cancel must stop preparation")
        } catch is CancellationError {}
    }

    @MainActor @Test func unsupportedRowRolesDoNotBecomeLocalPresses() async {
        for role in ["AXRow", "AXListItem", "AXOutlineRow", "AXCell"] {
            let local = LocalCommandRouter(frontWindow: { snapshot([UIAttributes(role: role, title: "Project")]) })
            #expect(await local.route("select project") == nil)
        }
    }

    @MainActor @Test func numberedListChoices() async throws {
        let local = LocalCommandRouter(frontWindow: {
            snapshot(["Project A", "Project B", "Project C"].map { UIAttributes(role: "AXLink", title: $0) })
        })
        let route = try await local.route("select project", settings: Settings()) { options in
            #expect(options.count == 3)
            #expect(TargetChoice.number("Two.", count: options.count) == 2)
            #expect(TargetChoice.number("3", count: options.count) == 3)
            #expect(TargetChoice.number("4", count: options.count) == nil)
            // Spelled-out ordinals answer the same prompt as cardinals.
            #expect(TargetChoice.number("second", count: options.count) == 2)
            #expect(TargetChoice.number("The third.", count: options.count) == 3)
            #expect(TargetChoice.number("the second one", count: options.count) == 2)
            #expect(TargetChoice.number("second one", count: options.count) == 2)
            #expect(TargetChoice.number("fifth", count: options.count) == nil)
            // A fractional answer must not truncate to a valid choice.
            for answer in ["two point five", "2.5", "one and a half", "second one and a half"] {
                #expect(TargetChoice.number(answer, count: options.count) == nil, "\(answer)")
            }
            #expect(!TargetChoice.isNumberAttempt("two point five"), "A fraction is not a choice")
            return options[1].id
        }
        #expect(route?.action == .press("e3"))
    }

    @Test func nearbyNamesEmailsAndIdentifiers() {
        let spelling = NearbySpelling("Katelyn GitHub sam@example.com fetchData build_index")
        #expect(spelling.correct("ask kaitlin about get hub.") == "ask Katelyn about GitHub.")
        #expect(spelling.correct("sam@example.com") == "sam@example.com")
        #expect(spelling.correct("samn@example.com") == "sam@example.com")
        #expect(spelling.correct("fetch data and build index") == "fetchData and build_index")
    }

    @Test func ordinaryWordsAndWeakMatchesStayUnchanged() {
        let spelling = NearbySpelling("userID Send Window User_Name Katelyn Kaitlyn")
        for phrase in ["user id", "send this window", "kaitlin", "unrelated text"] {
            #expect(spelling.correct(phrase) == phrase)
        }
        #expect(NearbySpelling("").correct("get hub") == "get hub")
    }
}

@MainActor private final class CorrectionRecorder: Planner {
    var heard = [String]()
    func next() async throws -> Action { .done("Done") }
    func observe(_ result: ActionResult) {}
    func correct(_ text: String) -> Bool { heard.append(text); return true }
}

extension IdaUXTests {
    @MainActor @Test func screenSpellingStaysOutOfRemoteCorrectionsAndDrafts() {
        let planner = CorrectionRecorder()
        let queue = Corrections()
        for local in [false, true] {
            queue.add("get hub", pointer: nil, local: "GitHub")
            queue.fold(into: planner, loopback: local)
            #expect(queue.drain() == ["get hub"])
        }
        #expect(planner.heard == ["get hub", "GitHub"])
    }

    @MainActor private func spellingSession(for tree: AXLiveCache.Snapshot) async throws -> (DictationPreload, AXLiveCache) {
        // Await the fixture read and keep it fresh regardless of how long the test runner is busy.
        let instant = ContinuousClock.now
        let cache = AXLiveCache(cachesUnobserved: true, now: { instant },
                                focused: { (tree.pid, WindowID(tree.window)) }, read: { _ in tree })
        _ = await cache.snapshot(for: tree.pid)
        try #require(cache.cached(tree.pid) != nil)
        let session = DictationPreload(cache: cache, now: { instant }, pointer: { .zero }, hitTest: { _, _, _ in nil })
        session.start()
        return (session, cache)
    }

    @MainActor @Test func spellingExcludesSecureAndMaskedFields() async throws {
        let tree = snapshot([UIAttributes(role: "AXStaticText", value: "fetchData"),
                             UIAttributes(role: "AXTextField", value: "Katelyn", secure: true),
                             UIAttributes(role: "AXStaticText", value: "GitHub sk-" + String(repeating: "x", count: 32))])
        #expect(tree.tree.masked.last?.originalValue != nil)
        let (session, _) = try await spellingSession(for: tree)
        defer { session.finish(.cancelled) }
        #expect(session.spelled("fetch data") == "fetchData")
        #expect(session.spelled("kaitlin get hub") == "kaitlin get hub")
    }

    @MainActor @Test func spellingRequiresCurrentWindow() async throws {
        let tree = snapshot([UIAttributes(role: "AXTextField", value: "Katelyn", focused: true)])
        let (session, cache) = try await spellingSession(for: tree)
        defer { session.finish(.cancelled) }
        #expect(session.spelled("kaitlin") == "Katelyn")
        cache.invalidate()
        #expect(session.spelled("kaitlin") == "kaitlin")
    }
}
