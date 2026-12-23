import AppKit

package struct TargetChoice: Identifiable, Sendable {
    package let id: String
    package let label: String
    package let role: String
    package let app: String
    package let hint: String

    package static func number(_ text: String, count: Int) -> Int? {
        let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        return (1...max(count, 1)).first {
            $0 <= count && (String($0) == words || formatter.string(from: NSNumber(value: $0)) == words)
        }
    }
}

package typealias ChooseTarget = @MainActor ([TargetChoice]) async -> String?

extension LocalCommandRouter {
    static func candidates(_ label: String, in descriptions: [String: UIAttributes],
                           app: String, position: (String) -> CGPoint?) -> [TargetChoice] {
        let target = normalized(label)
        guard !target.isEmpty else { return [] }
        let roles = pressable.union(["AXRow", "AXCell", "AXListItem", "AXOutlineRow"])
        let hits = descriptions.filter { _, info in
            guard roles.contains(info.role), !info.secure, info.enabled else { return false }
            let name = normalized(info.title.isEmpty ? info.value : info.title)
            return name == target || name.hasPrefix(target + " ")
        }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        // A partial label alone must never silently trigger a new shortcut.
        if hits.count == 1, let info = hits.first?.value,
           normalized(info.title.isEmpty ? info.value : info.title) != target { return [] }
        return hits.enumerated().map { index, hit in
            let info = hit.value
            let hint = hits.count > 1 ? position(hit.key).map {
                "x \($0.x.rounded().formatted()), y \($0.y.rounded().formatted())"
            } : nil
            return TargetChoice(id: hit.key, label: SecretRedactor.redact(info.title.isEmpty ? info.value : info.title),
                                role: info.role, app: app, hint: hint ?? "Item \(index + 1)")
        }
    }
}
