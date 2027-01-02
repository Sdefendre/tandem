import AppKit

package struct TargetChoice: Identifiable, Sendable {
    package let id: String
    package let label: String
    package let role: String
    package let app: String
    package let hint: String

    package init(id: String, label: String, role: String, app: String, hint: String) {
        self.id = id
        self.label = label
        self.role = role
        self.app = app
        self.hint = hint
    }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        return formatter
    }()

    private static func numberWords(_ text: String) -> String {
        let padding = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var words = text.lowercased().trimmingCharacters(in: padding)
        if words.hasPrefix("number ") { words.removeFirst(7) }
        if words.hasPrefix("the ") { words.removeFirst(4) }
        // "the second one", "one please". Only a trailing filler word, never a leading one,
        // so "one and a half" and "second one and a half" still fail below.
        if words.hasSuffix(" one") { words.removeLast(4) }
        if words.hasSuffix(" please") { words.removeLast(7) }
        return words.trimmingCharacters(in: padding)
    }

    /// Spelled-out ordinals, as in "the second one". NumberFormatter only reads cardinals.
    private static let ordinals = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5,
        "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10
    ]

    /// The cardinal or ordinal value of a whole answer, before it is range-checked.
    /// Only whole numbers count: the spell-out formatter also reads "two point five",
    /// and truncating that would silently pick the second item.
    private static func value(of words: String) -> Int? {
        if let value = Int(words) { return value }
        if let value = ordinals[words] { return value }
        let whole = NSRange(location: 0, length: words.utf16.count)
        var parsed = whole
        var value: AnyObject?
        try? formatter.getObjectValue(&value, for: words, range: &parsed)
        guard let number = value as? NSNumber, parsed == whole,
              number.doubleValue.rounded() == number.doubleValue,
              let value = Int(exactly: number.doubleValue) else { return nil }
        return value
    }

    /// Retry out-of-range answers, but let a new instruction like "first open Notes" through.
    package static func isNumberAttempt(_ text: String) -> Bool {
        value(of: numberWords(text)) != nil
    }

    package static func number(_ text: String, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let value = value(of: numberWords(text)), (1...count).contains(value) else { return nil }
        return value
    }
}

package typealias ChooseTarget = @MainActor ([TargetChoice]) async -> String?

extension LocalCommandRouter {
    typealias Control = (id: String, info: UIAttributes)

    static func candidates(_ label: String, in descriptions: [String: UIAttributes],
                           exactRole: String? = nil, allowPrefix: Bool = true) -> [Control] {
        let target = normalized(label)
        guard !target.isEmpty else { return [] }
        // An exact title wins over longer labels. Prefixes only group similar
        // items for an explicit choice, never for an automatic press.
        let eligible = descriptions.filter { _, info in
            let supported = exactRole.map { $0 == info.role } ?? pressable.contains(info.role)
            return supported && !info.secure && info.enabled && (exactRole == nil || !info.title.isEmpty)
        }
        func name(_ info: UIAttributes) -> String {
            normalized(info.title.isEmpty ? info.value : info.title)
        }
        var matches = eligible.filter { name($0.value) == target }
        if matches.isEmpty, allowPrefix {
            matches = eligible.filter { name($0.value).hasPrefix(target + " ") }
            if matches.count < 2 { return [] }
        }
        return matches.map { (id: $0.key, info: $0.value) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Reading frame hints can require multiple AX calls per control. Wait until a prompt is needed.
    static func choices(for hits: [Control], app: String, position: (String) -> CGPoint?) -> [TargetChoice] {
        return hits.enumerated().map { index, hit in
            let info = hit.info
            let hint = position(hit.id).map {
                "x \($0.x.rounded().formatted()), y \($0.y.rounded().formatted())"
            }
            return TargetChoice(id: hit.id, label: SecretRedactor.redact(info.title.isEmpty ? info.value : info.title),
                                role: info.role, app: app, hint: hint ?? "Item \(index + 1)")
        }
    }
}
