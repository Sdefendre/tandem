import Foundation

/// Narrow offline handling for a spoken or typed request to launch one common
/// macOS app. This intentionally accepts no paths, URLs, arguments, or follow-up
/// clauses. Everything outside this grammar remains the planner's responsibility.
package enum LocalLaunchRouter {
    private static let applications = [
        "app store": "App Store",
        "calendar": "Calendar",
        "calculator": "Calculator",
        "contacts": "Contacts",
        "dictionary": "Dictionary",
        "facetime": "FaceTime",
        "finder": "Finder",
        "mail": "Mail",
        "maps": "Maps",
        "messages": "Messages",
        "music": "Music",
        "notes": "Notes",
        "photos": "Photos",
        "podcasts": "Podcasts",
        "preview": "Preview",
        "reminders": "Reminders",
        "safari": "Safari",
        "system settings": "System Settings",
        "textedit": "TextEdit",
        "tv": "TV",
        "voice memos": "Voice Memos"
    ]

    static func permittedAction(for request: String, settings: Settings) -> Action? {
        guard settings.permits("open_app") else { return nil }
        return action(for: request)
    }

    static func action(for request: String) -> Action? {
        requestedName(request).flatMap { applications[$0] }.map(Action.openApp)
    }

    package static func requestedName(_ request: String) -> String? {
        var normalized = request
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "?!,.\u{2026}"))

        // Exact utterance shapes only. In particular, this rejects "open Calendar
        // and Mail", file paths, URLs, and an app name followed by any argument.
        normalized = normalized.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        for phrase in ["hey tandem, ", "tandem, ", "can you ", "could you ", "would you ", "please "]
            where normalized.hasPrefix(phrase) {
            normalized.removeFirst(phrase.count)
        }
        if normalized.hasSuffix(" please") {
            normalized.removeLast(" please".count)
            if normalized.last == "," { normalized.removeLast() }
        }
        let prefixes = ["open up ", "open ", "launch ", "start ", "bring up ", "pull up ", "switch to "]
        guard let prefix = prefixes.first(where: { normalized.hasPrefix($0) }) else { return nil }
        var app = String(normalized.dropFirst(prefix.count))
        for article in ["my ", "the "] where app.hasPrefix(article) {
            app.removeFirst(article.count)
            break
        }
        if app.hasSuffix(" app") { app.removeLast(4) }
        return app.isEmpty ? nil : app
    }
}
