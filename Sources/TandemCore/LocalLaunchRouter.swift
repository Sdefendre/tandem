import Foundation

/// Narrow offline handling for a spoken or typed request to launch one common
/// macOS app. This intentionally accepts no paths, URLs, arguments, or follow-up
/// clauses. Everything outside this grammar remains the planner's responsibility.
enum LocalLaunchRouter {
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
        var normalized = request
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "?!,."))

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
        return applications[app].map(Action.openApp)
    }
}

@MainActor
final class LocalLaunchPlanner: Planner {
    private let action: Action
    private let appName: String
    private var result: ActionResult?

    init(action: Action) {
        self.action = action
        if case .openApp(let name) = action { appName = name } else { appName = "app" }
    }

    func next() async throws -> Action {
        guard let result else { return action }
        if result.failed { return .done("Couldn't open \(appName). \(result.text)") }
        return .done("Opened \(appName).")
    }

    func observe(_ result: ActionResult) { self.result = result }
}
