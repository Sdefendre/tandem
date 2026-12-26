import Foundation

public extension Action {
    /// Keep untrusted strings bounded in the button. The review always has the full value.
    var confirmTitle: String { confirmTitle(control: nil) }

    func confirmTitle(control: String?) -> String {
        func named(_ verb: String, _ value: String) -> String {
            guard !value.isEmpty, value.count <= 20, Self.reveal(value) == value,
                  !value.contains(where: \.isNewline) else { return verb }
            return verb + " " + value
        }
        switch self {
        case .typeText: return "Type"
        case .setValue: return "Set value"
        case .press(let id):
            let title = control?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return named("Press", title.isEmpty ? id : title)
        case .keyCombo(let keys): return named("Press", keys.lowercased() == "return" ? "Return" : keys)
        case .openApp(let name): return named("Open", name)
        case .clickAt: return "Click"
        case .openFolder: return "Open in Finder"
        case .createNote: return "Create note"
        case .openURL: return "Open in Safari"
        case .getUITree: return "Share window text"
        case .screenshot: return "Share screenshot"
        case .runAppleScript: return "Run AppleScript"
        case .scroll(let direction, _, _): return "Scroll " + direction.rawValue
        default: return name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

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
    var reviewText: String { reviewText(compact: false) }

    /// One line per argument in the panel. Keep the same counts and visible escapes.
    package func reviewText(compact: Bool) -> String {
        let arguments: [(String, String)] = switch self {
        case .listApps, .getUITree, .screenshot, .clearAnnotations: []
        case .annotate(let marks, let replace): [("marks", String(describing: marks)), ("replace", String(replace))]
        case .openFolder(let path): [("folder", path)]
        case .createNote(let text): [("note", text)]
        case .openURL(let url): [("url", url)]
        case .openApp(let name): [("app", name)]
        case .press(let id): [("element", id)]
        case .setValue(let id, let value): [("element", id), ("value", value)]
        case .typeText(let text): [("text", text), ("target", "focused control")]
        case .keyCombo(let keys): [("keys", keys)]
        case .clickAt(let x, let y): [("x", "\(x)"), ("y", "\(y)")]
        case .highlight(let id): [("element", id)]
        case .scroll(let direction, let amount, let id):
            [("direction", direction.rawValue), ("amount", "\(amount)")] + (id.map { [("element", $0)] } ?? [])
        case .runAppleScript(let script): [("script", script)]
        case .wait(let milliseconds): [("milliseconds", "\(milliseconds)")]
        case .done(let summary): [("summary", summary)]
        }
        let body = arguments.map { label, value in
            "\(label) (\(value.count) characters):" + (compact ? " " : "\n") + Self.reveal(value)
        }
        return (["action: \(name)"] + body).joined(separator: compact ? "\n" : "\n\n")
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

/// Carry the inspected title alongside the existing Approval callback without
/// parsing untrusted window text or changing the action that will be executed.
package enum ReviewTarget {
    @TaskLocal package static var title: String?
}
