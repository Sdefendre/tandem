import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import TandemCore

private func field(_ value: String, focused: Bool = false) -> UIAttributes {
    UIAttributes(role: "AXTextField", title: "Name", value: value, focused: focused)
}

private func button(_ title: String = "OK", focused: Bool = false) -> UIAttributes {
    UIAttributes(role: "AXButton", title: title, focused: focused)
}

/// An untitled control, like most fields and static text on macOS.
private func untitled(_ value: String, role: String = "AXTextField", id: String = "", focused: Bool = false) -> UIAttributes {
    UIAttributes(role: role, value: value, identifier: id, focused: focused)
}

private func window(_ nodes: [UIAttributes], title: String = "Form", app: Int32 = 42, id: Int = 1,
                    incomplete: Bool = false) -> WindowState {
    WindowState(app: app, window: WindowID(tag: id), nodes: [UIAttributes(role: "AXWindow", title: title)] + nodes,
                incomplete: incomplete)
}

private func check(_ before: WindowState?, _ after: WindowState?) -> ChangeReport { UIDiff.report(before, after) }

/// A fake desktop holding one app with a form window. Dispatched actions change it the way the app would:
/// typing fills the focused field, and Tab clears Name and moves focus to the next control.
@MainActor
private final class FormDesktop: Desktop {
    struct Read: Equatable { var window: Int, pid: pid_t }

    var pid: pid_t = 42
    var frontPID: pid_t = 42
    var noApp = false
    var frontWindow = 1
    var windows: [Int: [UIAttributes]] = [1: [field("", focused: true), button()], 2: [button("Replace")]]
    var selection: NSRange? = NSRange(location: 0, length: 0)
    var countLimit = 160
    /// Reads (1-based) that fail.
    var unreadable = Set<Int>()
    var reads = [Read]()
    var dispatched = [Action]()
    var now = ContinuousClock.now
    var sleeps = [Duration]()
    var onWake: (@MainActor (FormDesktop) -> Void)?
    /// Runs inside the n-th read (1-based), while the executor is suspended on it.
    var duringRead = [Int: @MainActor (FormDesktop) -> Void]()
    /// Replaces the default reaction to a dispatched action.
    var react: (@MainActor (Action, inout [UIAttributes]) -> Void)?

    var trusted: Bool { true }
    var front: (pid: pid_t, name: String)? { noApp ? nil : (frontPID, frontPID == pid ? "Form" : "Other") }

    func openApplication(_ name: String, selectedApplication: URL?) async throws -> ActionResult {
        dispatched.append(.openApp(name))
        return ActionResult(frontmostApp: name, pid: pid, previousPID: pid)
    }

    func window(of pid: pid_t) -> WindowID? { pid == self.pid ? WindowID(tag: frontWindow) : nil }

    func snapshot(_ window: WindowID, of pid: pid_t, keep: Bool) async -> WindowSnapshot? {
        guard let tag = (1...9).first(where: { WindowID(tag: $0) == window }), pid == self.pid,
              let nodes = windows[tag] else { return nil }
        reads.append(Read(window: tag, pid: pid))
        duringRead[reads.count]?(self)
        if unreadable.contains(reads.count) { return nil }
        let root: [UIAttributes] = [UIAttributes(role: "AXWindow", title: tag == 1 ? "Form" : "Save As")] + nodes
        let tree = UITree(root: 0, countLimit: countLimit, attributes: { root[$0] },
                          children: { $0 == 0 ? Array(1..<root.count) : [] })
        let focused = FocusedSelection.read(in: tree) { _ in selection }
        return WindowSnapshot(tree, app: pid, window: window, selection: focused)
    }

    var appFocusUnavailable = false
    var directlyFocusedID: String?

    func reportsFocus(_ id: String, in window: WindowID) -> Bool {
        window == self.window(of: pid) && directlyFocusedID == id
    }

    func focus(of pid: pid_t) -> FocusLookup {
        if appFocusUnavailable { return .unavailable }
        guard let index = windows[frontWindow]?.firstIndex(where: \.focused) else { return .other }
        return .retained("e" + String(index + 2))
    }

    func forget() {}
    var controlFrame = CGRect(x: 140, y: 60, width: 80, height: 30)
    func frame(of id: String, matching info: UIAttributes) -> CGRect? {
        guard id == "e3", windows[frontWindow]?.last == info else { return nil }
        return controlFrame
    }

    var scrollFrame: CGRect? = CGRect(x: 0, y: 0, width: 100, height: 20)

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        sleeps.append(deadline - now)
        now = deadline
        onWake?(self)
    }

    func dispatch(_ action: Action, pid: pid_t, window: WindowID?, inspected: [String: UIAttributes]?,
                  reviewedFocus: String?, highlight: @MainActor (CGPoint, String) -> Void) async throws -> String? {
        dispatched.append(action)
        var nodes = windows[frontWindow] ?? []
        if let react {
            react(action, &nodes)
        } else if case .typeText(let text) = action, let focus = nodes.firstIndex(where: \.focused) {
            nodes[focus].value += text
        } else if case .keyCombo("tab") = action, let focus = nodes.firstIndex(where: \.focused) {
            if let name = nodes.firstIndex(where: { $0.title == "Name" }) { nodes[name].value = "" }
            nodes[focus].focused = false
            nodes[(focus + 1) % nodes.count].focused = true
        }
        windows[frontWindow] = nodes
        return nil
    }
}

@MainActor
struct ChangeCheckTests {
    @Test func duplicateFieldsPreserveTheProposedValue() async throws {
        let loop = Loop([.getUITree, .setValue(id: "e2", value: "Ada")])
        loop.desktop.windows[1] = [field(""), field(""), button("Name"), untitled("Name")]
        loop.executor.chooseTarget = { items in
            #expect(items.map(\.id) == ["e2", "e3"])
            return items.last?.id
        }
        #expect(await loop.run())
        #expect(loop.desktop.dispatched == [.setValue(id: "e3", value: "Ada")])
        #expect(loop.observed.last?.contains("selected e3 instead of e2") == true)
    }

    @Test func plannerPressChecksExactLabelsAndWindow() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        desktop.windows[1] = [button("Save"), button("Save As…"), untitled("Send", role: "AXButton"), button("Send")]
        _ = try await executor.execute(.getUITree)
        #expect(executor.reviewTitle(for: .press("e4")) == "Send")
        #expect(try await executor.resolvePress(.press("e4")) == .press("e4"))
        var prompts = 0
        executor.chooseTarget = { items in prompts += 1; return items.last?.id }
        #expect(try await executor.resolvePress(.press("e2")) == .press("e2"))
        #expect(prompts == 0)
        #expect(try await executor.resolvePress(.press("e4")) == .press("e5"))
        #expect(prompts == 1)
        executor.chooseTarget = { _ in desktop.frontWindow = 2; return "e5" }
        await #expect(throws: AgentError.windowChanged) { _ = try await executor.resolvePress(.press("e4")) }
        #expect(executor.reviewTitle(for: .press("e2")) == nil)
        #expect(!executor.context(for: .press("e2")).contains("Save"))
    }

    @Test func retainedFieldCanConfirmFocusWhenAppLookupFails() async throws {
        for action: Action in [.typeText("hello"), .keyCombo("return")] {
            let desktop = FormDesktop()
            let executor = MacExecutor(desktop: desktop)
            _ = try await executor.execute(.getUITree)
            let reviewed = executor.context(for: action)
            #expect(reviewed.contains("Name"))
            desktop.appFocusUnavailable = true
            desktop.directlyFocusedID = "e2"
            #expect(executor.context(for: action) == reviewed)
            #expect(try await !executor.execute(action).failed)
            #expect(desktop.dispatched == [action])
        }
    }

    @Test func focusFallbackOnlyAcceptsTheReviewedElement() async throws {
        for directID in ["e2", "e3", ""] {
            let desktop = FormDesktop()
            let executor = MacExecutor(desktop: desktop)
            _ = try await executor.execute(.getUITree)
            let action = Action.typeText("hello")
            #expect(executor.context(for: action).contains("Name"))
            desktop.duringRead[2] = {
                $0.appFocusUnavailable = true
                $0.directlyFocusedID = directID
            }
            let result = try await executor.execute(action)
            #expect(result.failed == (directID != "e2"))
            #expect(desktop.dispatched == (directID == "e2" ? [action] : []))
        }
    }

    @Test func unreadableReviewedFocusStopsBeforeInput() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        _ = try await executor.execute(.getUITree)
        let action = Action.typeText("hello")
        #expect(executor.context(for: action).contains("Name"))
        desktop.duringRead[2] = { $0.windows[1] = [field(""), button()] }
        let result = try await executor.execute(action)
        #expect(result.failed)
        #expect(desktop.dispatched.isEmpty)
    }

    @Test func focusChangesInvalidateNamedInputReview() async throws {
        for action: Action in [.typeText("hello"), .keyCombo("return")] {
            let desktop = FormDesktop()
            let executor = MacExecutor(desktop: desktop)
            _ = try await executor.execute(.getUITree)
            let before = executor.context(for: action)
            #expect(before.contains("Name"))
            // Even a stale positive from the old object must not override another focused ID.
            desktop.directlyFocusedID = "e2"
            desktop.windows[1] = [field(""), button("OK", focused: true)]
            let after = executor.context(for: action)
            #expect(!after.contains("Name"))
            #expect(after != before)
            desktop.duringRead[2] = { $0.windows[1] = [field("", focused: true), button()] }
            let result = try await executor.execute(action)
            #expect(result.failed)
            #expect(desktop.dispatched.isEmpty)
        }
    }

    @Test func plannerSeesUserSelectedPressTarget() async {
        let loop = Loop([.getUITree, .press("e2")])
        loop.desktop.windows[1] = [button("Send"), button("Send")]
        loop.executor.chooseTarget = { $0.last?.id }
        #expect(await loop.run())
        #expect(loop.desktop.dispatched == [.press("e3")])
        #expect(loop.observed.last?.hasPrefix("User selected e3 instead of e2 for this press.") == true)
    }

    @Test func annotationsUseOnlyCurrentInspectedBoundsAndNeverDispatchInput() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop, ownPID: 999)
        var renders = [[Annotation]]()
        executor.renderAnnotations = { renders.append($0); return true }
        let mark = Action.annotate([.circle(id: "e3"), .arrow(id: "e3"), .label(id: "e3", text: "OK")])
        #expect(try await executor.execute(mark).failed)
        #expect(try await !executor.execute(.getUITree).failed)
        #expect(try await !executor.execute(mark).failed)
        #expect(renders == [[.circle(desktop.controlFrame),
                             .arrow(from: CGPoint(x: 76, y: 12), to: CGPoint(x: 180, y: 75)),
                             .label(at: CGPoint(x: 180, y: 122), text: "OK")]])
        let bad = Action.annotate([.circle(id: "e3"), .circle(id: "e99")], replace: true)
        #expect(try await executor.execute(bad).failed)
        desktop.frontWindow = 2
        #expect(try await executor.execute(mark).failed)
        desktop.frontWindow = 1
        desktop.windows[1]?[1] = button("Cancel")
        #expect(try await executor.execute(mark).failed)
        #expect(renders.count == 1)
        desktop.noApp = true
        let label = Annotation.label(at: CGPoint(x: 12, y: 23), text: "Next")
        #expect(try await !executor.execute(.annotate([.positioned(label)])).failed)
        #expect(renders.last?.count == 4)
        #expect(try await !executor.execute(.clearAnnotations).failed)
        #expect(renders.last == [])
        #expect(desktop.dispatched.isEmpty)
        #expect(desktop.reads.count == 1)
    }

    // MARK: Comparison

    @Test func valueChangeOnTextField() {
        let report = check(window([field(""), button()]), window([field("hello"), button()]))
        #expect(report.summary == "1 change: value of text field 'Name' changed '' -> 'hello'")
        #expect(report.counts == "1 change (1 value)")
    }

    @Test func menuAppearing() {
        let menu = [UIAttributes(role: "AXMenu"), UIAttributes(role: "AXMenuItem", title: "Copy"),
                    UIAttributes(role: "AXMenuItem", title: "Paste")]
        let report = check(window([field("")]), window([field("")] + menu))
        #expect(report.summary == "3 changes: added menu; added menu item 'Copy'; added menu item 'Paste'")
        #expect(report.counts == "3 changes (3 added)")
    }

    @Test func focusMoving() {
        let report = check(window([field("", focused: true), button()]), window([field(""), button(focused: true)]))
        #expect(report.summary == "1 change: focus moved to button 'OK'")
    }

    @Test func cappedReportsCountEveryChangeButQuoteOnlyDisplayedValues() {
        let old = (1...80).map { UIAttributes(role: "AXTextField", title: "Label \($0)", value: "old") }
        let new = old.map { node in var item = node; item.value = "new"; return item }
        var quoted = [String]()
        let report = UIDiff.report(window(old), window(new)) { quoted.append($0); return $0 }
        #expect(report.counts == "80 changes (80 value)")
        #expect(report.summary.hasSuffix("; and 75 more"))
        #expect(quoted.filter { $0 == "old" }.count == UIDiff.listLimit)
        #expect(quoted.filter { $0 == "new" }.count == UIDiff.listLimit)
    }

    @Test func identicalPartialAndUnknownSnapshotsStillReportUncertainty() {
        let partial = window([button()], incomplete: true)
        let unknown = window([UIAttributes(role: "AXButton", identityKnown: false)])
        #expect(check(partial, partial).summary == UIDiff.partialUnchanged)
        #expect(check(unknown, unknown).summary == UIDiff.partialUnchanged)
    }

    @Test func identicalSnapshots() {
        let state = window([field("hello", focused: true), button()])
        #expect(check(state, state).summary == "No change detected.")
        #expect(check(state, state).withheld.summary == "No change detected.")
    }

    @Test func windowOrAppChanged() {
        let before = window([field("hello")])
        #expect(check(before, window([field("hello")], app: 7)).summary == "Frontmost app changed; windows not compared.")
        #expect(check(before, window([button("Replace")], title: "Save As", id: 2)).summary
                == "Front window changed; not compared.")
        #expect(check(before, nil).summary == "Front window closed or unreadable; not compared.")
        #expect(check(before, window([field("hello")], title: "Form — Edited")).summary
                == "1 change: window title 'Form' -> 'Form — Edited'")
    }

    @Test func stateChanges() {
        let row = UIAttributes(role: "AXRow", title: "Inbox")
        var selected = row
        selected.selected = true
        var disabled = button()
        disabled.enabled = false
        let report = check(window([button(), row]), window([disabled, selected]))
        #expect(report.summary == "2 changes: button 'OK' disabled; row 'Inbox' selected")
        #expect(report.counts == "2 changes (1 enabled, 1 selected)")
    }

    @Test func withheldTextHasNoNamesOrValues() {
        let report = check(window([field("hello", focused: true), button()], title: "Secret plans"),
                           window([field(""), button(focused: true)], title: "Secret plans"))
        #expect(report.withheld.summary == "2 changes (1 value, 1 focus); text withheld pending approval")
        for text in [report.withheld.summary, report.withheld.counts] {
            for leaked in ["Name", "hello", "OK", "Secret", "text field", "button", "'"] {
                #expect(!text.contains(leaked))
            }
        }
    }

    @Test func bigDiffIsCapped() {
        let many = (1...60).map { button("Button number \($0) with a fairly long accessible title") }
        let report = check(window([]), window(many))
        #expect(report.summary.count <= UIDiff.lengthLimit)
        #expect(report.summary.hasPrefix("60 changes: added button 'Button number 1 with"))
        #expect(report.counts == "60 changes (60 added)")
    }

    @Test func maskedReplacementsStillCountWithoutRevealingEitherValue() {
        func snapshot(_ token: String) -> WindowState {
            let tree = UITree(root: 0, attributes: { $0 == 0 ? UIAttributes(role: "AXWindow") : field(token) },
                              children: { $0 == 0 ? [1] : [] })
            return WindowSnapshot(tree, app: 42, window: WindowID(tag: 1)).state
        }
        let first = snapshot(Fake.openAI)
        let second = snapshot(Fake.openAI.replacingOccurrences(of: "FAKE0", with: "FAKE1"))
        #expect(check(first, first).summary == UIDiff.unchanged)
        let report = check(first, second)
        #expect(report.counts == "1 change (1 value)")
        #expect(!report.summary.contains("sk-proj-"))
        #expect(!report.summary.contains("FAKE"))
        #expect(!report.summary.contains("characters"))
    }

    @Test func redactBeforeTruncatingExcerpts() {
        let report = check(window([field(Fake.openAI)]), window([field("updated")]))
        #expect(!report.summary.contains("sk-proj-"))
        #expect(report.summary.contains("updated"))
    }

    @Test func longValuesKeepTheirStart() {
        let token = "example-" + String(repeating: "a", count: 60)
        let report = check(window([field(token)]), window([field(token + "!")]))
        #expect(report.summary.count < 200)
        #expect(report.summary.contains("'example-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa…' -> 'example-"))
        #expect(report.summary.hasSuffix("(68 -> 69 characters)"))
        #expect(!report.summary.contains("'…"))
    }

    // MARK: Look-alike controls

    @Test func insertingAnUntitledDuplicate() {
        let report = check(window([untitled("a", focused: true), untitled("b")]),
                           window([untitled("x"), untitled("a", focused: true), untitled("b")]))
        #expect(report.summary == "1 change: added text field 'x'")
        let blank = check(window([untitled(""), untitled("")]), window([untitled(""), untitled(""), untitled("")]))
        #expect(blank.summary == "1 change: added text field")
    }

    @Test func removingAnUntitledDuplicate() {
        let report = check(window([untitled("x"), untitled("a", focused: true), untitled("b")]),
                           window([untitled("a", focused: true), untitled("b")]))
        #expect(report.summary == "1 change: removed text field 'x'")
    }

    @Test func bannerInsertedAtTop() {
        let form = [untitled("Welcome", role: "AXStaticText"), untitled("Name:", role: "AXStaticText"),
                    field("Ada", focused: true), button()]
        let report = check(window(form), window([untitled("Error: Name is taken", role: "AXStaticText")] + form))
        #expect(report.summary == "1 change: added static text 'Error: Name is taken'")
        #expect(report.counts == "1 change (1 added)")
    }

    /// When look-alike controls all change at once, the report counts them instead of guessing pairs.
    @Test func ambiguousDuplicatesReportCounts() {
        let report = check(window([untitled("a", focused: true), untitled("b")]),
                           window([untitled("c", focused: true), untitled("d")]))
        #expect(report.summary == "2 changes: 2 × text field changed")
        #expect(report.counts == "2 changes (2 changed)")
    }

    @Test func uniqueValuesMatchAcrossReorderingButDuplicateValuesRemainAmbiguous() {
        var selected = untitled("unique")
        selected.selected = true
        let old = [untitled("duplicate"), untitled("unique"), untitled("duplicate")]
        let new = [selected, untitled("replaced"), untitled("other")]
        let report = check(window(old), window(new))
        #expect(report.counts == "3 changes (1 selected, 2 changed)")
        #expect(report.summary == "3 changes: text field selected; 2 × text field changed")
        #expect(check(window(old), window(new, incomplete: true)).summary == UIDiff.partialUnchanged)
    }

    @Test func identifierMatchesUntitledControls() {
        let report = check(window([untitled("Ada", id: "first"), untitled("Byron", id: "last")]),
                           window([untitled("Ada", id: "first"), untitled("K", id: "middle"), untitled("King", id: "last")]))
        #expect(report.summary == "2 changes: value of text field changed 'Byron' -> 'King'; added text field 'K'")
    }

    /// A truncated snapshot can't show that an element left, only that it fell past the cutoff.
    @Test func partialReadDoesNotPairDuplicateValues() {
        var inserted = untitled("A")
        inserted.enabled = false
        let report = check(window([untitled("A"), untitled("B")]),
                           window([inserted, untitled("C")], incomplete: true))
        #expect(report.summary == UIDiff.partialUnchanged)
    }

    @Test func unknownStatesCannotConfirmTransitions() {
        var before = button()
        before.enabled = false
        before.selected = true
        before.focused = true
        var after = button()
        after.enabledKnown = false
        after.selectedKnown = false
        after.focusKnown = false
        let tree = UITree(root: 0, attributes: { _ in after }, children: { _ in [Int]() })
        #expect(tree.incomplete)
        #expect(check(window([before]), window([after], incomplete: true)).summary == UIDiff.partialUnchanged)
        #expect(check(window([after], incomplete: true), window([before])).summary == UIDiff.partialUnchanged)
    }

    @Test func failedValueReadDoesNotMeanCleared() {
        var unknown = field("")
        unknown.valueKnown = false
        let before = window([field("hello")])
        #expect(check(before, window([unknown], incomplete: true)).summary == UIDiff.partialUnchanged)
        #expect(check(before, window([field("")])).summary.contains("cleared"))
    }

    @Test func partialComparisonNeverReportsRemovals() {
        let full = [untitled("Welcome", role: "AXStaticText"), field("Ada"), button()]
        let cut = [untitled("Error", role: "AXStaticText"), untitled("Welcome", role: "AXStaticText"), field("Ada")]
        let report = check(window(full), window(cut, incomplete: true))
        #expect(report.summary == "1 change in a partial comparison: added static text 'Error'")
        #expect(check(window(full), window(Array(full.dropLast()), incomplete: true)).summary
                == UIDiff.partialUnchanged)
    }

    /// Text inserted above two look-alikes in a truncated read isn't paired with the one cut off.
    @Test func partialComparisonDoesNotPairLookAlikes() {
        let before = [untitled("A", role: "AXStaticText"), untitled("B", role: "AXStaticText")]
        let after = [untitled("Error", role: "AXStaticText"), untitled("A", role: "AXStaticText")]
        #expect(check(window(before), window(after, incomplete: true)).summary == UIDiff.partialUnchanged)
        // A titled control is still one element on both sides.
        #expect(check(window([field(""), button()]), window([field("x")], incomplete: true)).summary
                == "1 change in a partial comparison: value of text field 'Name' changed '' -> 'x'")
    }

    /// An edited look-alike in a partial comparison: no invented focus move or removal.
    @Test func partialComparisonClaimsNothingAboutAmbiguousEdits() {
        let before = window([untitled("A", focused: true), button()], incomplete: true)
        let after = [untitled("AB", focused: true), button()]
        #expect(check(before, window(after, incomplete: true)).summary == UIDiff.partialUnchanged)
        #expect(check(before, window(after)).summary == UIDiff.partialUnchanged)
    }

    /// Repeated titles are look-alikes too, even when an unchanged one cancels out.
    @Test func partialComparisonChecksUniquenessBeforeCancelling() {
        #expect(check(window([field("A"), field("B")]), window([field("Error"), field("A")], incomplete: true)).summary
                == UIDiff.partialUnchanged)
    }

    /// Redaction sees each full value before it is cut. A 40-character npm token cut to 39 would no longer
    /// match the pattern below.
    @Test func redactionRunsBeforeExcerpts() {
        let token = "npm_" + String(repeating: "A", count: 36)
        let redact = { (text: String) in
            text.replacingOccurrences(of: "npm_[A-Za-z0-9]{36}", with: "[npm token]", options: .regularExpression)
        }
        let many = (1...30).map { button("Button \($0) " + token) }
        let report = UIDiff.report(window([field("")]), window([field(token)] + many), redact: redact)
        #expect(report.summary.hasPrefix("31 changes: value of text field 'Name' changed '' -> '[npm token]'"))
        #expect(report.summary.contains("added button 'Button 1 [npm token]'"))
        #expect(!report.summary.contains("npm_"))
    }

    @Test func treeMarksEveryCutoff() {
        // Node n has children 10n+1 ... 10n+k, where k comes from `counts`.
        func tree(_ counts: [Int: Int], depthLimit: Int = 10, failing: Int? = nil) -> UITree<Int> {
            UITree(root: 0, depthLimit: depthLimit, attributes: { UIAttributes(role: "AXButton", title: "\($0)") },
                   children: { node in node == failing ? nil : (0..<(counts[node] ?? 0)).map { node * 10 + 1 + $0 } })
        }
        #expect(!tree([0: 2, 1: 1]).incomplete)
        #expect(tree([0: 2, 1: 1], depthLimit: 1).incomplete)
        #expect(!tree([0: 2], depthLimit: 1).incomplete)
        #expect(tree([0: 2, 1: 1], failing: 1).incomplete)
        let wide = UITree(root: -1, attributes: { UIAttributes(role: "AXButton", title: "\($0)") },
                          children: { $0 == -1 ? Array(0..<81) : [] })
        #expect(wide.incomplete)
        #expect(wide.lines.count == 81)
    }

    /// A control inserted above 80 siblings pushes the last one past the child limit. It wasn't removed.
    @Test func childLimitReportsPartialNotRemoved() async throws {
        let desktop = FormDesktop()
        desktop.windows[1] = (1...80).map { button("Row \($0)") }
        desktop.react = { _, nodes in nodes.insert(untitled("Saved", role: "AXStaticText"), at: 0) }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("cmd+s"))
        #expect(result.text == "1 change in a partial comparison: added static text 'Saved'")
    }

    // MARK: MacExecutor sequence: capture, guard, dispatch, settle, capture, compare

    /// Typing "hello" succeeded, then Tab moved focus and the app cleared the field.
    @Test func tabClearsTypedValue() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let typed = try await executor.execute(.typeText("hello"))
        #expect(typed.text == "1 change: value of text field 'Name' changed '' -> 'hello'")
        let tabbed = try await executor.execute(.keyCombo("tab"))
        #expect(tabbed.text == "2 changes: value of text field 'Name' cleared 'hello' -> ''; focus moved to button 'OK'")
        #expect(tabbed.change?.counts == "2 changes (1 value, 1 focus)")
        #expect(desktop.dispatched == [.typeText("hello"), .keyCombo("tab")])
        #expect(desktop.reads == Array(repeating: FormDesktop.Read(window: 1, pid: 42), count: 4))
        #expect(desktop.sleeps.isEmpty)
    }

    @Test func settlingStopsOnFirstChangedRead() async throws {
        let desktop = FormDesktop()
        let start = desktop.now
        desktop.onWake = { if $0.sleeps.count == 2 { $0.windows[1]?[0].value = "ready" } }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("left"))
        #expect(desktop.now - start == .milliseconds(50))
        #expect(desktop.sleeps == [.milliseconds(25), .milliseconds(25)])
        #expect(desktop.reads.count == 4) // before, immediate, 25 ms, 50 ms
        #expect(result.change?.counts == "1 change (1 value)")
    }

    @Test func settlingIncludesReadTimeAndClipsLastSleep() async throws {
        let desktop = FormDesktop()
        let start = desktop.now
        desktop.duringRead[2] = { $0.now += .milliseconds(12) }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("left"))
        #expect(desktop.now - start == .milliseconds(180))
        #expect(desktop.sleeps.last == .milliseconds(18))
        #expect(result.change?.summary == UIDiff.unchanged)
    }

    @Test func noNewTraversalStartsWhenTheBudgetIsSpent() async throws {
        let desktop = FormDesktop()
        let start = desktop.now
        desktop.duringRead[2] = { $0.now += .milliseconds(160) }
        desktop.duringRead[3] = { $0.now += .milliseconds(160) }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("left"))
        #expect(desktop.now - start == .milliseconds(180))
        #expect(desktop.reads.count == 2)
        #expect(result.change?.summary == UIDiff.unchanged)
    }

    @Test func focusChangeDuringPollStopsBeforeSleepingAgain() async throws {
        let desktop = FormDesktop()
        desktop.duringRead[2] = { $0.frontPID = 99 }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("left"))
        #expect(desktop.sleeps.isEmpty)
        #expect(result.text == "Frontmost app changed; windows not compared.")
    }

    @Test func settlingStopsWithoutReadingTheNewTarget() async throws {
        for switchesApps in [true, false] {
            let desktop = FormDesktop()
            desktop.onWake = {
                if switchesApps { $0.frontPID = 99 } else { $0.frontWindow = 2 }
            }
            let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("left"))
            #expect(desktop.sleeps == [.milliseconds(25)])
            #expect(desktop.reads == Array(repeating: FormDesktop.Read(window: 1, pid: 42), count: 2))
            #expect(result.text == (switchesApps ? "Frontmost app changed; windows not compared."
                                                 : "Front window changed; not compared."))
        }
    }

    @Test func paneScrollRequiresFreshMatchingInspection() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let pane = UIAttributes(role: "AXScrollArea", title: "Messages")
        desktop.windows[1] = [field(""), pane]
        let scroll = try Tool.decode(name: "scroll", arguments: #"{"direction":"right","amount":4,"id":"e3"}"#)
        #expect(scroll.reviewText.contains("e3"))
        #expect(try await executor.execute(scroll).failed)
        _ = try await executor.execute(.getUITree)
        desktop.windows[1] = [field(""), button()]
        #expect(try await executor.execute(scroll).failed)
        _ = try await executor.execute(.getUITree)
        #expect(try await executor.execute(scroll).failed)
        desktop.windows[1] = [field(""), pane]
        _ = try await executor.execute(.getUITree)
        #expect(try await !executor.execute(scroll).failed)
        #expect(try await executor.execute(scroll).failed)
        _ = try await executor.execute(.getUITree)
        desktop.frontWindow = 2
        _ = executor.context(for: scroll)
        #expect(try await executor.execute(scroll).failed)
        #expect(desktop.dispatched == [scroll])
    }

    @Test func uninspectedClicksNeverAskForApproval() async throws {
        var restricted = Settings()
        restricted.allowedTools = ["click_at"]
        #expect(throws: ToolHost.MissingInspection.self) { try ToolHost.specs(for: restricted) }
        let click = Action.clickAt(x: 120, y: 80)
        let loop = Loop([click, .getUITree, click, click])
        _ = await loop.run()
        #expect(loop.reasons.count == 2)
        #expect(loop.desktop.dispatched == [click])
        #expect(loop.observed.first?.contains("get_ui_tree") == true)
        #expect(loop.observed.last?.contains("get_ui_tree") == true)

        let desktop = FormDesktop()
        let mac = MacExecutor(desktop: desktop)
        var approvals = [Action]()
        let host = ToolHost(settings: .init(), executor: mac, approve: { action, _, _ in
            approvals.append(action)
            return true
        })
        let args = #"{"x":120,"y":80}"#
        #expect(try await host.call("click_at", arguments: args).failed)
        #expect(try await !host.call("get_ui_tree", arguments: "{}").failed)
        desktop.frontWindow = 2
        #expect(try await host.call("click_at", arguments: args).failed)
        #expect(approvals == [.getUITree] && desktop.dispatched.isEmpty)
    }

    @Test func layoutChangesInvalidateCoordinatesEvenInTheSameWindow() async throws {
        for action: Action in [.scroll(direction: .down, amount: 3), .press("e3"), .setValue(id: "e2", value: "Ada"),
                               .typeText("Draft"), .keyCombo("tab"), .clickAt(x: 1, y: 2),
                               .openApp("Form"), .openFolder("not-a-standard-folder")] {
            let desktop = FormDesktop()
            let mac = MacExecutor(desktop: desktop)
            let click = Action.clickAt(x: 120, y: 80)
            #expect(try await !mac.execute(.getUITree).failed)
            _ = try await mac.execute(action)
            #expect(try await mac.execute(click).failed, "Stale after \(action.name)")
            #expect(!desktop.dispatched.contains(click))
            #expect(try await !mac.execute(.getUITree).failed)
            #expect(try await !mac.execute(click).failed)
        }
    }

    @Test func freshApprovalCannotRebindOldCoordinatesOrReviveAnOldID() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let click = Action.clickAt(x: 120, y: 80)
        _ = try await executor.execute(.getUITree)
        desktop.frontWindow = 2
        _ = executor.context(for: click)
        #expect(try await executor.execute(click).failed)
        desktop.frontWindow = 1
        _ = executor.context(for: .press("e3"))
        #expect(try await executor.execute(.press("e3")).failed)
        #expect(try await executor.execute(click).failed)
        desktop.unreadable.insert(desktop.reads.count + 1)
        #expect(try await executor.execute(.getUITree).failed)
        #expect(try await executor.execute(click).failed)
        #expect(desktop.dispatched.isEmpty)
        #expect(try await !executor.execute(.getUITree).failed)
        #expect(try await !executor.execute(click).failed)
        #expect(desktop.dispatched == [click])
    }

    @Test func scrollSettlesWithoutAChangeReport() async throws {
        let desktop = FormDesktop()
        desktop.onWake = { $0.scrollFrame?.origin.y -= 20 }
        let result = try await MacExecutor(desktop: desktop).execute(.scroll(direction: .down, amount: 5))
        #expect(desktop.sleeps == [.milliseconds(25)])
        #expect(result.text == "Scroll dispatched.")
        #expect(result.change == nil)
    }

    @Test func cancellationWhileSettlingStopsPolling() async {
        let desktop = FormDesktop()
        desktop.onWake = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let run = Task { try await MacExecutor(desktop: desktop).execute(.keyCombo("left")) }
        switch await run.result {
        case .success: Issue.record("Settling ignored cancellation")
        case .failure(let error): #expect(error is CancellationError)
        }
        #expect(desktop.sleeps.count == 1)
        #expect(desktop.reads.count == 2)
    }

    /// Another window of the same app comes forward while the before snapshot is read.
    @Test func staleWindowIsNotDispatched() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        desktop.duringRead[1] = { $0.frontWindow = 2 }
        let typed = try await executor.execute(.typeText("hello"))
        #expect(typed.failed)
        #expect(typed.text == "Front window changed. Inspect the UI again.")
        #expect(desktop.dispatched.isEmpty)

        // An inspected element can't be pressed once a sheet has replaced its window.
        desktop.frontWindow = 1
        _ = try await executor.execute(.getUITree)
        desktop.duringRead[desktop.reads.count + 1] = { $0.frontWindow = 2 }
        let pressed = try await executor.execute(.press("e3"))
        #expect(pressed.text == "Front window changed. Inspect the UI again.")
        #expect(desktop.dispatched.isEmpty)
        desktop.frontWindow = 1
        let reinspect = try await executor.execute(.press("e3"))
        #expect(reinspect.text == "Element changed. Inspect the UI again.")
    }

    /// The action opens another window of the same app: it is reported, never read.
    @Test func newWindowAfterDispatchIsNotRead() async throws {
        let desktop = FormDesktop()
        desktop.react = { _, _ in desktop.frontWindow = 2 }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("cmd+s"))
        #expect(result.text == "Front window changed; not compared.")
        #expect(desktop.reads == [FormDesktop.Read(window: 1, pid: 42)])
    }

    /// The window existed but couldn't be read before the action. Nothing "appeared".
    @Test func unreadableBeforeSnapshotIsReportedAsSuch() async throws {
        let desktop = FormDesktop()
        desktop.unreadable = [1]
        let result = try await MacExecutor(desktop: desktop).execute(.typeText("hi"))
        #expect(result.text == "Front window unreadable before the action; not compared.")
        #expect(desktop.dispatched == [.typeText("hi")])
        #expect(desktop.reads.count == 1)
    }

    /// Focus flickers to another app during the before snapshot: only the approved app is read, and
    /// nothing is sent.
    @Test func focusFlickerReadsOnlyTheApprovedApp() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        desktop.duringRead[1] = { $0.frontPID = 99 }
        let result = try await executor.execute(.typeText("hello"))
        #expect(result.text == "Focus changed.")
        #expect(desktop.dispatched.isEmpty)
        #expect(desktop.reads == [FormDesktop.Read(window: 1, pid: 42)])
    }

    /// Stop pressed during the after snapshot: the truncated read is never compared.
    @Test func cancellationDuringCaptureThrows() async throws {
        let desktop = FormDesktop()
        desktop.duringRead[2] = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let executor = MacExecutor(desktop: desktop)
        // Its own task, so the cancellation doesn't reach the test.
        let run = Task { try await executor.execute(.typeText("hello")) }
        switch await run.result {
        case .success(let result): Issue.record("Compared a cancelled read: \(result.text)")
        case .failure(let error): #expect(error is CancellationError)
        }
        #expect(desktop.dispatched == [.typeText("hello")])
    }

    /// A banner appears at the top of a window too large to read in full, pushing the last element out.
    @Test func truncatedWindowReportsPartialNotRemoved() async throws {
        let desktop = FormDesktop()
        desktop.windows[1] = [untitled("Welcome", role: "AXStaticText"), field("Ada", focused: true), button()]
        desktop.countLimit = 4
        desktop.react = { _, nodes in nodes.insert(untitled("Saved", role: "AXStaticText"), at: 0) }
        let result = try await MacExecutor(desktop: desktop).execute(.keyCombo("cmd+s"))
        #expect(!result.text.contains("removed"))
        #expect(result.change?.counts.contains("partial") == true)
    }

    // MARK: Repeated actions

    @Test func selectedRangeAcceptsOnlyValidAXRanges() {
        func decode(_ location: Int, _ length: Int) -> NSRange? {
            var range = CFRange(location: location, length: length)
            return AXReader.selectedRange(AXValueCreate(.cfRange, &range))
        }
        #expect(decode(7, 0) == NSRange(location: 7, length: 0))
        #expect(decode(7, 2) == NSRange(location: 7, length: 2))
        #expect(decode(-1, 0) == nil)
        #expect(decode(NSNotFound, 0) == nil)
        #expect(decode(0, -1) == nil)
        #expect(decode(Int.max - 1, 3) == nil)
        var point = CGPoint.zero
        let wrongType = AXValueCreate(.cgPoint, &point)
        #expect(AXReader.selectedRange(wrongType) == nil)
        #expect(AXReader.selectedRange(nil) == nil)
    }

    @Test(arguments: ["left", "right", "up", "down", "shift+right"])
    func movingCaretOrSelectionDoesNotBlockNavigation(keys: String) async throws {
        let desktop = FormDesktop()
        let action = Action.keyCombo(keys)
        desktop.windows[1] = [UIAttributes(role: "AXTextArea", value: "a\nb\nc\nd\ne\nf\ng\nh\ni", focused: true)]
        desktop.selection = NSRange(location: 8, length: 0)
        desktop.react = { [unowned desktop] _, _ in
            switch keys {
            case "shift+right": desktop.selection?.length += 1
            case "left": desktop.selection?.location -= 1
            case "right": desktop.selection?.location += 1
            case "up": desktop.selection?.location -= 2
            default: desktop.selection?.location += 2
            }
        }
        let executor = MacExecutor(desktop: desktop)
        for _ in 1...4 {
            let result = try await executor.execute(action)
            #expect(!result.failed)
            #expect(result.change == UIDiff.plain(UIDiff.unchanged))
        }
        #expect(desktop.dispatched == Array(repeating: action, count: 4))
    }

    @Test func stationaryCaretStillBlocksTheThirdAttempt() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("left")
        desktop.windows[1] = [field("abc", focused: true)]
        for _ in 1...2 { #expect(try await executor.execute(action).text == UIDiff.unchanged) }
        #expect(try await executor.execute(action).failed)
        #expect(desktop.dispatched == [action, action])

        // Only the caret moved between attempts, outside Tandem.
        desktop.selection?.location = 2
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(desktop.dispatched == [action, action, action])
    }

    @Test(arguments: ["AXTextField", "AXTextArea", "AXComboBox", "AXGroup"])
    func unreadableSelectionDoesNotCountAsUnchanged(role: String) async throws {
        let desktop = FormDesktop()
        desktop.windows[1] = [UIAttributes(role: role, focused: true)]
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("shift+left")
        desktop.selection = nil
        for _ in 1...3 { #expect(try await executor.execute(action).text == UIDiff.unchanged) }
        #expect(desktop.dispatched.count == 3)
    }

    @Test func nonTextControlStillCountsUnchangedAttempts() async throws {
        let desktop = FormDesktop()
        desktop.windows[1] = [button(focused: true)]
        desktop.selection = nil
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("left")
        for _ in 1...2 { #expect(try await executor.execute(action).text == UIDiff.unchanged) }
        #expect(try await executor.execute(action).failed)
        #expect(desktop.dispatched.count == 2)
    }

    @Test func missingOrAmbiguousFocusDoesNotSupplyASelection() {
        for nodes in [[field("")], [field("", focused: true), button(focused: true)]] {
            let tree = UITree(root: 0, attributes: { nodes[$0] },
                              children: { $0 == 0 ? Array(1..<nodes.count) : [] })
            let selection = FocusedSelection.read(in: tree) { _ in
                Issue.record("Read a range without a unique focused element")
                return nil
            }
            #expect(selection == .unavailable)
        }
    }

    @Test(arguments: [true, false])
    func movingOrLosingTheRangeAfterDispatchBreaksTheStreak(unreadable: Bool) async throws {
        let desktop = FormDesktop()
        desktop.windows[1] = [field("abc", focused: true)]
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("right")
        _ = try await executor.execute(action)
        desktop.react = { [unowned desktop] _, _ in
            desktop.selection = unreadable ? nil : NSRange(location: 1, length: 0)
        }
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        // Restore the initial range to test the after-read independently of the next before-read.
        desktop.react = nil
        desktop.selection = NSRange(location: 0, length: 0)
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(desktop.dispatched.count == 3)
    }

    @Test func repeatedActionIsReviewedButNotDispatchedAgain() async {
        let action = Action.typeText("hello")
        let loop = Loop([action, action, action])
        loop.desktop.react = { _, _ in }
        _ = await loop.run()
        #expect(loop.reasons.count == 3)
        #expect(loop.disclosures == Array(repeating: Policy.changeNotice, count: 3))
        #expect(loop.desktop.dispatched == [action, action])
        #expect(loop.observed == [UIDiff.unchanged, UIDiff.unchanged,
                                  "This action left the screen unchanged twice in a row. Try a different approach."])
    }

    @Test func mcpReviewsEveryAttemptAndRefusesFurtherRepeats() async throws {
        let desktop = FormDesktop()
        var reviews = [Action]()
        let host = ToolHost(settings: Settings(), executor: MacExecutor(desktop: desktop)) { action, _, _ in
            reviews.append(action)
            return true
        }
        for index in 1...4 {
            let result = try await host.call("key_combo", arguments: #"{"keys":"left"}"#)
            #expect(result.failed == (index > 2))
        }
        #expect(reviews == Array(repeating: .keyCombo("left"), count: 4))
        #expect(desktop.dispatched == Array(repeating: .keyCombo("left"), count: 2))
    }

    @Test func changedResultBreaksTheStreak() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("left")
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        desktop.react = { _, nodes in nodes[0].value = "changed" }
        #expect(try await executor.execute(action).change?.counts == "1 change (1 value)")
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(try await executor.execute(action).failed)
        #expect(desktop.dispatched.count == 4)
    }

    @Test func differentArgumentsOrInspectionBreakTheStreak() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let left = Action.keyCombo("left")
        for action in [left, left, .keyCombo("right"), left, left, .getUITree, left, left] {
            #expect(try await !executor.execute(action).failed)
        }
        #expect(try await executor.execute(left).failed)
        #expect(desktop.dispatched.count == 7)
    }

    @Test func partialComparisonsDoNotCountAsUnchanged() async throws {
        let desktop = FormDesktop()
        desktop.countLimit = 2
        let executor = MacExecutor(desktop: desktop)
        for _ in 1...3 {
            #expect(try await executor.execute(.keyCombo("left")).text == UIDiff.partialUnchanged)
        }
        #expect(desktop.dispatched.count == 3)
    }

    @Test func externalChangeAllowsTheSameActionAgain() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("left")
        for _ in 1...2 { _ = try await executor.execute(action) }
        desktop.windows[1]?[0].value = "updated"
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(desktop.dispatched.count == 3)
    }

    @Test func interruptedDispatchBreaksTheStreak() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        let action = Action.keyCombo("left")
        _ = try await executor.execute(action)
        desktop.onWake = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let run = Task { try await executor.execute(action) }
        await #expect(throws: CancellationError.self) { try await run.value }
        desktop.onWake = nil
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(try await executor.execute(action).text == UIDiff.unchanged)
        #expect(desktop.dispatched.count == 4)
    }

    @Test func newRunStartsWithNoRepeats() async {
        let action = Action.keyCombo("left")
        let loop = Loop([action, action])
        _ = await loop.run()
        loop.script = [action, .done("ok")]
        _ = await loop.run()
        #expect(loop.desktop.dispatched == [action, action, action])
    }

    // MARK: Approval, through AgentLoop and MacExecutor

    @Test func unreviewedStepSendsOnlyCounts() async {
        let loop = Loop([.typeText("hello"), .keyCombo("tab")])
        _ = await loop.run()
        #expect(loop.reasons.count == 1)
        #expect(loop.observed == ["1 change: value of text field 'Name' changed '' -> 'hello'",
                                  "2 changes (1 value, 1 focus); text withheld pending approval"])
        #expect(loop.trail == loop.observed)
    }

    @Test func reviewedStepShowsTheNoticeOnItsOwn() async {
        let loop = Loop([.typeText("hello")])
        _ = await loop.run()
        #expect(loop.disclosures == [Policy.changeNotice])
        #expect(loop.reasons.allSatisfy { !$0.contains(Policy.changeNotice) })
        #expect(loop.observed == ["1 change: value of text field 'Name' changed '' -> 'hello'"])
    }

    /// Another window of the same app comes forward while the user reviews a typing step.
    @Test func approvalBindsTheWindow() async throws {
        for action: Action in [.typeText("hello"), .keyCombo("cmd+delete"), .clickAt(x: 10, y: 10)] {
            let loop = Loop([action])
            if case .clickAt = action { _ = try await loop.executor.execute(.getUITree) }
            loop.whileDeciding = { $0.frontWindow = 2 }
            _ = await loop.run()
            #expect(loop.reasons.count == 1)
            #expect(loop.stopped == "Target changed during approval.")
            #expect(loop.desktop.dispatched.isEmpty)
            #expect(loop.observed.isEmpty)
        }
    }

    /// A step bound to one window doesn't run if another came forward after its context was taken.
    @Test func executeChecksTheBoundWindow() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        #expect(executor.context(for: .typeText("hi")) == "Form (42) window 1")
        desktop.frontWindow = 2
        let result = try await executor.execute(.typeText("hi"))
        #expect(result.text == "Target changed after approval.")
        #expect(desktop.dispatched.isEmpty && desktop.reads.isEmpty)
    }

    /// Approved while no app was in front, then an app appears: it was never approved.
    @Test func approvalWithoutAnAppDoesNotBindALaterOne() async throws {
        for action: Action in [.typeText("hi"), .getUITree, .keyCombo("tab")] {
            let desktop = FormDesktop()
            let executor = MacExecutor(desktop: desktop)
            desktop.noApp = true
            #expect(executor.context(for: action) == "No foreground app")
            #expect(executor.context(for: action) == "No foreground app")
            desktop.noApp = false
            let result = try await executor.execute(action)
            #expect(result.text == "Target changed after approval.")
            #expect(desktop.dispatched.isEmpty && desktop.reads.isEmpty)
        }
    }

    @Test func reviewedStepWithoutTreeToolSendsOnlyCounts() async {
        let loop = Loop([.typeText("hello")])
        loop.settings.allowedTools = ["type_text"]
        _ = await loop.run()
        #expect(loop.disclosures == [nil])
        #expect(loop.observed == ["1 change (1 value); text withheld pending approval"])
    }

    @Test func keyboardReleaseAwaitsSettleBeforeDispatch() async throws {
        @MainActor final class FakePanel: KeyboardPanel {
            var allowsKey = true
            var isKeyWindow = false
            var releasedTo: pid_t?
            func releaseKeyboard(to pid: pid_t) {
                if !allowsKey { releasedTo = pid }
            }
        }

        // No settle sleep when the panel does not hold key focus.
        let idleDesktop = FormDesktop()
        let idleExecutor = MacExecutor(desktop: idleDesktop)
        let idlePanel = FakePanel()
        idleExecutor.keyboardPanel = idlePanel
        #expect(try await !idleExecutor.execute(.typeText("hi")).failed)
        #expect(idlePanel.releasedTo == nil && idleDesktop.sleeps.isEmpty && idlePanel.allowsKey)

        // When the panel holds key focus, wait 80ms after releaseKeyboard so WindowServer settles before dispatch.
        for action: Action in [.typeText("hi"), .keyCombo("tab")] {
            let desktop = FormDesktop()
            let executor = MacExecutor(desktop: desktop)
            let panel = FakePanel()
            panel.isKeyWindow = true
            executor.keyboardPanel = panel
            desktop.onWake = { _ in
                #expect(!panel.allowsKey && desktop.dispatched.isEmpty)
                panel.isKeyWindow = false
            }
            let result = try await executor.execute(action)
            #expect(!result.failed)
            #expect(panel.releasedTo == desktop.pid && !panel.isKeyWindow && panel.allowsKey)
            #expect(desktop.sleeps.first == .milliseconds(80))
            #expect(desktop.dispatched == [action])
        }

        // If focus still hasn't dropped after the settle delay, refuse to send keys.
        let stuckDesktop = FormDesktop()
        let stuckExecutor = MacExecutor(desktop: stuckDesktop)
        let stuckPanel = FakePanel()
        stuckPanel.isKeyWindow = true
        stuckExecutor.keyboardPanel = stuckPanel
        let refused = try await stuckExecutor.execute(.typeText("hi"))
        #expect(refused.failed && refused.text.contains("keyboard focus"))
        #expect(stuckPanel.releasedTo == stuckDesktop.pid && stuckPanel.allowsKey)
        #expect(stuckDesktop.sleeps == [.milliseconds(80)] && stuckDesktop.dispatched.isEmpty)
    }
}

@MainActor
private final class Loop: Planner {
    var script: [Action]
    var settings = Settings()
    let desktop = FormDesktop()
    lazy var executor = MacExecutor(desktop: desktop)
    var observed = [String]()
    var reasons = [String]()
    var disclosures = [String?]()
    var trail = [String]()
    var stopped: String?
    var whileDeciding: @MainActor (FormDesktop) -> Void = { _ in }

    init(_ actions: [Action]) { script = actions + [.done("ok")] }
    func next() async throws -> Action { script.removeFirst() }
    func observe(_ result: ActionResult) { observed.append(result.text) }

    func run() async -> Bool {
        await AgentLoop.run(planner: self, executor: executor, settings: settings, onEvent: { event in
            if case .result(_, _, let change?) = event { self.trail.append(change.summary) }
            if case .stopped(let message) = event { self.stopped = message }
        }, confirm: { _, reason, disclosure in
            self.whileDeciding(self.desktop)
            self.reasons.append(reason)
            self.disclosures.append(disclosure)
            return true
        })
    }
}
