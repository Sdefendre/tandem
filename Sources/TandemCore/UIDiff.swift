import Foundation

/// The front window as the change check saw it at one moment.
struct WindowState: Equatable {
    /// Process ID of the frontmost app.
    var app: Int32
    /// Equal for the same window, e.g. the hash of its Accessibility element.
    var window: UInt
    /// The pruned `UITree` in traversal order. The window itself comes first.
    var nodes: [UIAttributes]
}

/// Where the change check reads the front window. Tests pass scripted states.
@MainActor protocol WindowSource {
    func capture() async -> WindowState?
}

extension WindowSource {
    /// Reads the front window again and reports how it differs from `before`.
    func result(since before: WindowState?) async -> ActionResult {
        let report = UIDiff.report(before, await capture())
        return ActionResult(report.summary, change: report)
    }
}

extension UITree {
    var ordered: [UIAttributes] { lines.indices.compactMap { descriptions["e\($0 + 1)"] } }
}

/// A bounded, local comparison of two window states. Only `summary` names elements or quotes values.
enum UIDiff {
    static let unchanged = "No change detected."
    static let listLimit = 5
    static let lengthLimit = 400

    enum Kind: String, CaseIterable {
        case title, value, focus, enabled, selected, added, removed
    }

    static func report(_ before: WindowState?, _ after: WindowState?) -> ChangeReport {
        func plain(_ text: String) -> ChangeReport { ChangeReport(summary: text, counts: text) }
        guard let before, let after else {
            if before != nil { return plain("Front window closed or unreadable; not compared.") }
            return plain(after == nil ? "No accessible window to compare." : "A front window appeared; not compared.")
        }
        guard before.app == after.app else { return plain("Frontmost app changed; windows not compared.") }
        guard before.window == after.window else { return plain("Front window changed; not compared.") }
        let changes = diff(before.nodes, after.nodes)
        guard !changes.isEmpty else { return plain(unchanged) }
        let total = "\(changes.count) change" + (changes.count == 1 ? "" : "s")
        let tally = Kind.allCases.compactMap { kind -> String? in
            let count = changes.filter { $0.kind == kind }.count
            return count == 0 ? nil : "\(count) \(kind.rawValue)"
        }
        var listed = changes.prefix(listLimit).map(\.text).joined(separator: "; ")
        if changes.count > listLimit { listed += "; and \(changes.count - listLimit) more" }
        var summary = total + ": " + listed
        if summary.count > lengthLimit { summary = String(summary.prefix(lengthLimit - 1)) + "…" }
        return ChangeReport(summary: summary, counts: total + " (" + tally.joined(separator: ", ") + ")")
    }

    /// Matches elements by role, title and occurrence, so an inserted sheet or menu doesn't shift the rest.
    static func diff(_ old: [UIAttributes], _ new: [UIAttributes]) -> [(kind: Kind, text: String)] {
        var found = [Kind: [String]]()
        func add(_ kind: Kind, _ text: String) { found[kind, default: []].append(text) }
        if let was = old.first, let now = new.first, was.title != now.title {
            add(.title, "window title \(quote(was.title)) -> \(quote(now.title))")
        }
        let before = keyed(old.dropFirst()), after = keyed(new.dropFirst())
        let oldIndex = Dictionary(uniqueKeysWithValues: before), newIndex = Dictionary(uniqueKeysWithValues: after)
        for (key, was) in before {
            guard let now = newIndex[key] else { add(.removed, "removed " + describe(was)); continue }
            if was.value != now.value {
                // Long text keeps a little context before the first difference.
                let skip = max(0, zip(was.value, now.value).prefix { $0 == $1 }.count - 10)
                func excerpt(_ text: String) -> String { quote((skip > 0 ? "…" : "") + text.dropFirst(skip)) }
                let verb = now.value.isEmpty ? "cleared" : "changed"
                add(.value, "value of \(describe(was)) \(verb) \(excerpt(was.value)) -> \(excerpt(now.value))")
            }
            if was.enabled != now.enabled { add(.enabled, describe(was) + (now.enabled ? " enabled" : " disabled")) }
            if was.selected != now.selected { add(.selected, describe(was) + (now.selected ? " selected" : " deselected")) }
        }
        for (key, now) in after where oldIndex[key] == nil { add(.added, "added " + describe(now)) }
        let wasFocused = before.first { $0.1.focused }, nowFocused = after.first { $0.1.focused }
        if wasFocused?.0 != nowFocused?.0 {
            if let nowFocused { add(.focus, "focus moved to " + describe(nowFocused.1)) }
            else if let wasFocused { add(.focus, "focus left " + describe(wasFocused.1)) }
        }
        return Kind.allCases.flatMap { kind in found[kind, default: []].map { (kind: kind, text: $0) } }
    }

    private static func keyed(_ nodes: ArraySlice<UIAttributes>) -> [(String, UIAttributes)] {
        var seen = [String: Int]()
        return nodes.map { node in
            let base = node.role + "\u{1F}" + node.title
            seen[base, default: 0] += 1
            return (base + "\u{1F}\(seen[base]!)", node)
        }
    }

    /// "AXTextField" titled "Name" reads as `text field 'Name'`.
    private static func describe(_ node: UIAttributes) -> String {
        var words = ""
        for character in node.role.hasPrefix("AX") ? node.role.dropFirst(2) : Substring(node.role) {
            if character.isUppercase, !words.isEmpty { words += " " }
            words += character.lowercased()
        }
        return node.title.isEmpty ? words : words + " " + quote(node.title)
    }

    private static func quote(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        return "'" + (flat.count > 40 ? String(flat.prefix(39)) + "…" : flat) + "'"
    }
}
