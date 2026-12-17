import Foundation
import Testing
@testable import TandemCore

private func field(_ value: String, focused: Bool = false) -> UIAttributes {
    UIAttributes(role: "AXTextField", title: "Name", value: value, focused: focused)
}

private func button(_ title: String = "OK", focused: Bool = false) -> UIAttributes {
    UIAttributes(role: "AXButton", title: title, focused: focused)
}

private func window(_ nodes: [UIAttributes], title: String = "Form", app: Int32 = 42, id: UInt = 1) -> WindowState {
    WindowState(app: app, window: id, nodes: [UIAttributes(role: "AXWindow", title: title)] + nodes)
}

/// Scripted front window states, read in order.
@MainActor private final class Script: WindowSource {
    var states: [WindowState?]
    init(_ states: WindowState?...) { self.states = states }
    func capture() async -> WindowState? { states.isEmpty ? nil : states.removeFirst() }
}

/// The executor's sequence: capture before dispatch, then capture again and compare.
@MainActor private func check(_ before: WindowState?, _ after: WindowState?) async -> ActionResult {
    let windows = Script(before, after)
    let first = await windows.capture()
    return await windows.result(since: first)
}

@MainActor
struct ChangeCheckTests {
    @Test func valueChangeOnTextField() async {
        let result = await check(window([field(""), button()]), window([field("hello"), button()]))
        #expect(result.text == "1 change: value of text field 'Name' changed '' -> 'hello'")
        #expect(result.change?.counts == "1 change (1 value)")
        #expect(!result.failed)
    }

    @Test func menuAppearing() async {
        let menu = [UIAttributes(role: "AXMenu"), UIAttributes(role: "AXMenuItem", title: "Copy"),
                    UIAttributes(role: "AXMenuItem", title: "Paste")]
        let result = await check(window([field("")]), window([field("")] + menu))
        #expect(result.text == "3 changes: added menu; added menu item 'Copy'; added menu item 'Paste'")
        #expect(result.change?.counts == "3 changes (3 added)")
    }

    @Test func focusMoving() async {
        let result = await check(window([field("", focused: true), button()]),
                                 window([field(""), button(focused: true)]))
        #expect(result.text == "1 change: focus moved to button 'OK'")
    }

    @Test func identicalSnapshots() async {
        let state = window([field("hello", focused: true), button()])
        let result = await check(state, state)
        #expect(result.text == "No change detected.")
        #expect(result.change?.withheld.summary == "No change detected.")
    }

    /// Typing "hello" succeeded, then Tab moved focus and the app cleared the field.
    @Test func tabClearsTypedValue() async {
        let windows = Script(window([field("", focused: true), button()]),
                             window([field("hello", focused: true), button()]),
                             window([field("hello", focused: true), button()]),
                             window([field(""), button(focused: true)]))
        let typed = await windows.result(since: await windows.capture())
        #expect(typed.text == "1 change: value of text field 'Name' changed '' -> 'hello'")
        let tabbed = await windows.result(since: await windows.capture())
        #expect(tabbed.text == "2 changes: value of text field 'Name' cleared 'hello' -> ''; focus moved to button 'OK'")
    }

    @Test func windowOrAppChanged() async {
        let before = window([field("hello")])
        let otherApp = await check(before, window([field("hello")], app: 7))
        #expect(otherApp.text == "Frontmost app changed; windows not compared.")
        let sheet = await check(before, window([button("Replace")], title: "Save As", id: 2))
        #expect(sheet.text == "Front window changed; not compared.")
        let closed = await check(before, nil)
        #expect(closed.text == "Front window closed or unreadable; not compared.")
        let renamed = await check(before, window([field("hello")], title: "Form — Edited"))
        #expect(renamed.text == "1 change: window title 'Form' -> 'Form — Edited'")
    }

    @Test func stateChanges() async {
        let row = UIAttributes(role: "AXRow", title: "Inbox")
        var selected = row
        selected.selected = true
        var disabled = button()
        disabled.enabled = false
        let result = await check(window([button(), row]), window([disabled, selected]))
        #expect(result.text == "2 changes: button 'OK' disabled; row 'Inbox' selected")
        #expect(result.change?.counts == "2 changes (1 enabled, 1 selected)")
    }

    @Test func withheldTextHasNoNamesOrValues() async throws {
        let result = await check(window([field("hello", focused: true), button()], title: "Secret plans"),
                                 window([field("", focused: false), button(focused: true)], title: "Secret plans"))
        let withheld = try #require(result.change?.withheld)
        #expect(withheld.summary == "2 changes (1 value, 1 focus); text withheld pending approval")
        for text in [withheld.summary, withheld.counts] {
            for leaked in ["Name", "hello", "OK", "Secret", "text field", "button", "'"] {
                #expect(!text.contains(leaked))
            }
        }
    }

    @Test func bigDiffIsCapped() async throws {
        let many = (1...60).map { button("Button number \($0) with a fairly long accessible title") }
        let result = await check(window([]), window(many))
        #expect(result.text.count <= UIDiff.lengthLimit)
        #expect(result.text.hasPrefix("60 changes: added button 'Button number 1 with"))
        #expect(result.change?.counts == "60 changes (60 added)")
        let longValue = String(repeating: "x", count: 5000)
        let edited = await check(window([field(longValue)]), window([field(longValue + "!")]))
        #expect(edited.text.count < 200)
        #expect(edited.text.contains("'…xxxxxxxxxx' -> '…xxxxxxxxxx!'"))
    }

    // MARK: Approval

    @Test func unreviewedStepSendsOnlyCounts() async throws {
        let loop = Loop(.keyCombo("tab"))
        _ = await loop.run()
        #expect(loop.reasons.isEmpty)
        #expect(loop.observed == ["2 changes (1 value, 1 focus); text withheld pending approval"])
        #expect(loop.trail == loop.observed)
    }

    @Test func reviewedStepSendsSummary() async throws {
        let loop = Loop(.typeText("hello"))
        _ = await loop.run()
        #expect(loop.reasons.count == 1)
        #expect(loop.reasons.first?.contains("changed window text") == true)
        #expect(loop.observed == [Loop.report.summary])
        #expect(loop.trail == loop.observed)
    }

    @Test func reviewedStepWithoutTreeToolSendsOnlyCounts() async throws {
        let loop = Loop(.typeText("hello"))
        loop.settings.allowedTools = ["type_text"]
        _ = await loop.run()
        #expect(loop.reasons.count == 1)
        #expect(loop.reasons.first?.contains("window text") == false)
        #expect(loop.observed == ["2 changes (1 value, 1 focus); text withheld pending approval"])
    }
}

@MainActor
private final class Loop: Planner, Executor {
    static let report = ChangeReport(
        summary: "2 changes: value of text field 'Name' cleared 'hello' -> ''; focus moved to button 'OK'",
        counts: "2 changes (1 value, 1 focus)")
    var script: [Action]
    var settings = Settings()
    var observed = [String]()
    var reasons = [String]()
    var trail = [String]()

    init(_ action: Action) { script = [action, .done("ok")] }
    func next() async throws -> Action { script.removeFirst() }
    func observe(_ result: ActionResult) { observed.append(result.text) }
    func context(for action: Action) -> String { "Form (42)" }
    func execute(_ action: Action) async throws -> ActionResult { ActionResult(Self.report.summary, change: Self.report) }

    func run() async -> Bool {
        await AgentLoop.run(planner: self, executor: self, settings: settings, onEvent: { event in
            if case .result(_, _, let change?) = event { self.trail.append(change.summary) }
        }, confirm: { _, reason in
            self.reasons.append(reason)
            return true
        })
    }
}
