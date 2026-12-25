import ApplicationServices
import Foundation

/// Identifies a window for the change check. Accessibility elements compare with `CFEqual`, never a hash.
struct WindowID: Equatable {
    private enum Storage {
        case element(AXUIElement)
        case tag(Int)
    }

    private let storage: Storage

    init(_ element: AXUIElement) { storage = .element(element) }
    /// A stand-in window for tests and the evidence harness.
    init(tag: Int) { storage = .tag(tag) }

    var element: AXUIElement? {
        if case .element(let element) = storage { return element }
        return nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.storage, rhs.storage) {
        case (.element(let a), .element(let b)): CFEqual(a, b)
        case (.tag(let a), .tag(let b)): a == b
        default: false
        }
    }
}

/// One window of the approved app as the change check saw it at one moment.
struct WindowState: Equatable {
    /// Process ID of the app the step was approved for.
    var app: Int32
    var window: WindowID
    /// The pruned `UITree` in traversal order. The window itself comes first.
    var nodes: [UIAttributes]
    /// The traversal stopped early, so elements past the cutoff are missing.
    var incomplete = false
}

/// A bounded, local comparison of two window states. Only `summary` names elements or quotes values.
enum UIDiff {
    static let unchanged = "No change detected."
    static let partialUnchanged = "Partial comparison (window too large to read fully); no change confirmed."
    static let listLimit = 5
    static let lengthLimit = 400

    enum Kind: String, CaseIterable {
        case title, value, focus, enabled, selected, changed, added, removed
    }

    struct Change {
        var kind: Kind
        var text: String
        /// Elements this entry stands for. Above 1 only for unmatched duplicates.
        var count = 1
    }

    static func plain(_ text: String) -> ChangeReport { ChangeReport(summary: text, counts: text, hasChanges: false) }

    /// `redact` runs on each full title and value before it is cut to an excerpt or the summary to its cap.
    static func report(_ before: WindowState?, _ after: WindowState?,
                       redact: (String) -> String = SecretRedactor.redact) -> ChangeReport {
        guard let before, let after else {
            if before != nil { return plain("Front window closed or unreadable; not compared.") }
            return plain(after == nil ? "No accessible window to compare." : "A front window appeared; not compared.")
        }
        guard before.app == after.app else { return plain("Frontmost app changed; windows not compared.") }
        guard before.window == after.window else { return plain("Front window changed; not compared.") }
        let partial = before.incomplete || after.incomplete
        guard before.nodes.allSatisfy(\.identityKnown), after.nodes.allSatisfy(\.identityKnown) else {
            return plain(partialUnchanged)
        }
        if before.nodes == after.nodes { return plain(partial ? partialUnchanged : unchanged) }
        var changes = diff(before.nodes, after.nodes, partial: partial, redact: redact)
        // A truncated snapshot lacks whatever came after its cutoff, so a shift across that cutoff would
        // read as an element leaving (after cut short) or arriving (before cut short). Don't claim either.
        if after.incomplete { changes.removeAll { $0.kind == .removed } }
        if before.incomplete { changes.removeAll { $0.kind == .added } }
        guard !changes.isEmpty else {
            return plain(partial ? partialUnchanged : unchanged)
        }
        let count = changes.reduce(0) { $0 + $1.count }
        var total = "\(count) change" + (count == 1 ? "" : "s")
        if partial { total += " in a partial comparison" }
        let tally = Kind.allCases.compactMap { kind -> String? in
            let n = changes.filter { $0.kind == kind }.reduce(0) { $0 + $1.count }
            return n == 0 ? nil : "\(n) \(kind.rawValue)"
        }
        var listed = changes.prefix(listLimit).map(\.text).joined(separator: "; ")
        if changes.count > listLimit { listed += "; and \(changes.count - listLimit) more" }
        var summary = total + ": " + listed
        if summary.count > lengthLimit { summary = String(summary.prefix(lengthLimit - 1)) + "…" }
        return ChangeReport(summary: summary, counts: total + " (" + tally.joined(separator: ", ") + ")", hasChanges: true)
    }

    /// Groups elements by role plus AXIdentifier when the app sets one, else by role plus title. Within a
    /// group, unchanged elements cancel out first, so inserting or removing a duplicate doesn't shift the
    /// rest. What remains pairs up only when that is unambiguous; otherwise the group reports counts.
    /// With `partial`, leftovers pair only when role and title or identifier name a single element.
    private static func diff(_ old: [UIAttributes], _ new: [UIAttributes], partial: Bool,
                             redact: (String) -> String) -> [Change] {
        func quote(_ text: String) -> String { UIDiff.quote(redact(text)) }
        func describe(_ node: UIAttributes, quoting value: Bool = false) -> String {
            UIDiff.describe(node, quoting: value, quote: quote)
        }
        var found = [Kind: [Change]]()
        func add(_ kind: Kind, _ text: @autoclosure () -> String, count: Int = 1) {
            // Reports list a prefix in kind order. Partial reads drop whole kinds only.
            // Count every entry, but skip formatting and quoting beyond that kind's prefix.
            let listed = (found[kind]?.count ?? 0) < listLimit
            found[kind, default: []].append(Change(kind: kind, text: listed ? text() : "", count: count))
        }
        if let was = old.first, let now = new.first, was.comparisonTitle != now.comparisonTitle {
            add(.title, "window title \(quote(was.title)) -> \(quote(now.title))")
        }
        let oldBody = old.dropFirst(), newBody = new.dropFirst()
        var order = [String](), oldGroups = [String: [UIAttributes]](), newGroups = [String: [UIAttributes]]()
        for (nodes, isOld) in [(oldBody, true), (newBody, false)] {
            for node in nodes {
                let key = group(node)
                if oldGroups[key] == nil, newGroups[key] == nil { order.append(key) }
                if isOld { oldGroups[key, default: []].append(node) } else { newGroups[key, default: []].append(node) }
            }
        }

        // Focus is reported once at the end, unless it stayed on a matched element or sits in a group
        // whose elements can't be told apart.
        var focusSettled = !oldBody.allSatisfy(\.focusKnown) || !newBody.allSatisfy(\.focusKnown)
        func compare(_ was: UIAttributes, _ now: UIAttributes) {
            if was.focused, now.focused { focusSettled = true }
            if was.comparisonTitle != now.comparisonTitle {
                add(.title, "title of \(describe(was)) \(quote(was.title)) -> \(quote(now.title))")
            }
            if was.valueKnown, now.valueKnown, was.comparisonValue != now.comparisonValue {
                func valueChange() -> String {
                    let verb = now.value.isEmpty ? "cleared" : "changed"
                    let from = quote(was.value), to = quote(now.value)
                    var text = "value of \(describe(was)) \(verb) \(from) -> \(to)"
                    if was.originalValue == nil, now.originalValue == nil, from == to {
                        text += " (\(was.value.count) -> \(now.value.count) characters)"
                    }
                    return text
                }
                add(.value, valueChange())
            }
            if was.enabledKnown, now.enabledKnown, was.enabled != now.enabled { add(.enabled, describe(was) + (now.enabled ? " enabled" : " disabled")) }
            if was.selectedKnown, now.selectedKnown, was.selected != now.selected { add(.selected, describe(was) + (now.selected ? " selected" : " deselected")) }
        }

        for key in order {
            var gone = [UIAttributes](), fresh = newGroups[key] ?? []
            for was in oldGroups[key] ?? [] {
                if let same = fresh.firstIndex(of: was) {
                    if was.focused { focusSettled = true }
                    fresh.remove(at: same)
                } else {
                    gone.append(was)
                }
            }
            // A value seen once on each side identifies the element even when focus or state changed.
            if !partial, !gone.isEmpty, !fresh.isEmpty, gone.count > 1 || fresh.count > 1 {
                // Pair only values occurring once on both sides, in original order.
                let oldValues = Dictionary(grouping: gone, by: \.comparisonValue)
                let newValues = Dictionary(grouping: fresh, by: \.comparisonValue)
                var paired = Set<String>()
                for was in gone {
                    let key = was.comparisonValue
                    guard !was.value.isEmpty, oldValues[key]?.count == 1,
                          let matches = newValues[key], matches.count == 1 else { continue }
                    compare(was, matches[0])
                    paired.insert(key)
                }
                gone.removeAll { paired.contains($0.comparisonValue) }
                fresh.removeAll { paired.contains($0.comparisonValue) }
            }
            // Across a cutoff, a leftover may be an edited element or one past the cutoff. Pair only an element
            // its role and title or identifier name uniquely on both sides, before unchanged ones cancelled.
            let sample = (oldGroups[key] ?? newGroups[key] ?? [])[0]
            let unique = oldGroups[key]?.count == 1 && newGroups[key]?.count == 1
            if partial, !gone.isEmpty || !fresh.isEmpty,
               !(unique && (!sample.title.isEmpty || !sample.identifier.isEmpty)) {
                // Claim nothing about these leftovers, including focus, unless one side has none.
                if gone.contains(where: \.focused) || fresh.contains(where: \.focused) { focusSettled = true }
                if !gone.isEmpty && !fresh.isEmpty { continue }
            }
            switch (gone.count, fresh.count) {
            case (0, _): for now in fresh { add(.added, "added " + describe(now, quoting: true)) }
            case (_, 0): for was in gone { add(.removed, "removed " + describe(was, quoting: true)) }
            case (1, 1): compare(gone[0], fresh[0])
            default:
                // Several look-alike elements changed at once. Pairing them by position would invent edits.
                if gone.contains(where: \.focused), fresh.contains(where: \.focused) { focusSettled = true }
                let label = describe(fresh[0]), paired = min(gone.count, fresh.count)
                add(.changed, "\(paired) × \(label) changed", count: paired)
                if fresh.count > paired { add(.added, "\(fresh.count - paired) × \(label) added", count: fresh.count - paired) }
                if gone.count > paired { add(.removed, "\(gone.count - paired) × \(label) removed", count: gone.count - paired) }
            }
        }

        if !focusSettled {
            if let now = newBody.first(where: \.focused) { add(.focus, "focus moved to " + describe(now)) }
            else if let was = oldBody.first(where: \.focused) { add(.focus, "focus left " + describe(was)) }
        }
        return Kind.allCases.flatMap { found[$0, default: []] }
    }

    private static func group(_ node: UIAttributes) -> String {
        node.identifier.isEmpty ? "t\u{1F}" + node.role + "\u{1F}" + node.comparisonTitle
                                : "i\u{1F}" + node.role + "\u{1F}" + node.identifier
    }

    /// "AXTextField" titled "Name" reads as `text field 'Name'`. An untitled element added or removed is
    /// named by its value instead, e.g. an error banner's static text.
    private static func describe(_ node: UIAttributes, quoting value: Bool, quote: (String) -> String) -> String {
        var words = ""
        for character in node.role.hasPrefix("AX") ? node.role.dropFirst(2) : Substring(node.role) {
            if character.isUppercase, !words.isEmpty { words += " " }
            words += character.lowercased()
        }
        if !node.title.isEmpty { return words + " " + quote(node.title) }
        return value && !node.value.isEmpty ? words + " " + quote(node.value) : words
    }

    /// Excerpts always keep the start of the text and never begin mid-value. Text reaches this function only
    /// through `diff`'s `redact`, which sees the full value: cutting first could leave a token fragment
    /// (`npm_` plus 35 characters, half a JWT) that `SecretRedactor` from #12 no longer recognizes.
    private static func quote(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        return "'" + (flat.count > 40 ? String(flat.prefix(39)) + "…" : flat) + "'"
    }
}
