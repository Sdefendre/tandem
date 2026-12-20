import Foundation

public extension Action {
    /// Direct calls from external clients need review for every mutation, even shortcuts
    /// the agent loop permits, and for sharing accessible text or pixels.
    var requiresApproval: Bool {
        switch self {
        case .listApps, .wait, .highlight, .annotate, .clearAnnotations, .done: false
        case .openFolder, .createNote, .openURL, .openApp, .getUITree, .press, .setValue,
             .typeText, .keyCombo, .clickAt, .scroll, .screenshot, .runAppleScript: true
        }
    }

    /// Every argument in full, with line breaks and invisible characters made visible.
    var reviewText: String {
        let arguments: [(String, String)] = switch self {
        case .listApps, .getUITree, .screenshot, .clearAnnotations: []
        case .annotate(let marks, let replace): [("marks", String(describing: marks)), ("replace", String(replace))]
        case .openFolder(let path): [("folder", path)]
        case .createNote(let text): [("note", text)]
        case .openURL(let url): [("url", url)]
        case .openApp(let name): [("app", name)]
        case .press(let id): [("element", id)]
        case .setValue(let id, let value): [("element", id), ("value", value)]
        case .typeText(let text): [("text", text)]
        case .keyCombo(let keys): [("keys", keys)]
        case .clickAt(let x, let y): [("x", "\(x)"), ("y", "\(y)")]
        case .highlight(let id): [("element", id)]
        case .scroll(let direction, let amount): [("direction", direction.rawValue), ("amount", "\(amount)")]
        case .runAppleScript(let script): [("script", script)]
        case .wait(let milliseconds): [("milliseconds", "\(milliseconds)")]
        case .done(let summary): [("summary", summary)]
        }
        let body = arguments.map { label, value in
            "\(label) (\(value.count) characters):\n\(Self.reveal(value))"
        }
        return (["action: \(name)"] + body).joined(separator: "\n\n")
    }

    static func reveal(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": out += "⏎\n"
            case "\r": out += "␍"
            case "\t": out += "⇥"
            default:
                let category = scalar.properties.generalCategory
                if category == .control || category == .format {
                    out += "⟨U+\(String(scalar.value, radix: 16, uppercase: true))⟩"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}
