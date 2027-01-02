import AppKit

// Deterministic, zero-token routing for short, unambiguous commands. Anything it does not
// recognize exactly falls through to the model. Architecture inspired by wrong-nebula/glide (MIT).
//
// Routed actions are ordinary `Action`s run by `AgentLoop`, so the allow list, `Policy`,
// approvals and the target-changed check all still apply.
@MainActor
final class LocalCommandRouter {
    static let shared = LocalCommandRouter()

    enum Command: Equatable {
        case selectedApplication(String, URL, String)
        case scroll(ScrollDirection, Int), keys(String), open(String), press(String), again, littleMore
    }

    struct Route {
        let action: Action
        var selectedApplication: (url: URL, bundleID: String)?
        /// The snapshot a `.press` ID refers to; the executor must act on exactly this tree.
        var window: AXLiveCache.Snapshot?
    }

    static let chords = [
        "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "new tab": "cmd+t", "reopen tab": "cmd+shift+t",
        "reload": "cmd+r", "refresh": "cmd+r", "go back": "cmd+[", "go forward": "cmd+]",
        "zoom in": "cmd+=", "zoom out": "cmd+-", "reset zoom": "cmd+0",
        "top of page": "cmd+up", "bottom of page": "cmd+down",
        "copy": "cmd+c", "paste": "cmd+v", "cut": "cmd+x", "undo": "cmd+z", "redo": "cmd+shift+z",
        "select all": "cmd+a", "save": "cmd+s", "minimize": "cmd+m", "hide": "cmd+h"
    ]
    static let pressable: Set = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                                 "AXLink", "AXMenuItem", "AXMenuBarItem", "AXDisclosureTriangle", "AXTab"]
    static let scrollStep = 5, scrollFar = 15

    private let resolveApp: @MainActor (String) -> String?
    private let frontWindow: @MainActor () async -> AXLiveCache.Snapshot?
    private(set) var last: Command?

    init(resolveApp: @escaping @MainActor (String) -> String? = { LocalCommandRouter.installedApp($0) },
         frontWindow: @escaping @MainActor () async -> AXLiveCache.Snapshot? = { await AXLiveCache.shared.frontmost() }) {
        self.resolveApp = resolveApp
        self.frontWindow = frontWindow
    }

    func resetHistory() { last = nil }
    func rememberLaunch(_ name: String, url: URL, bundleID: String) {
        last = .selectedApplication(name, url, bundleID)
    }

    func routeLaunch(_ goal: String, settings: Settings) -> Action? {
        guard case .openApp(let name)? = LocalLaunchRouter.permittedAction(for: goal, settings: settings)
        else { return nil }
        last = .open(name)
        return .openApp(name)
    }

    func route(_ goal: String, settings: Settings = Settings()) async -> Route? {
        try? await route(goal, settings: settings, choose: nil)
    }

    func route(_ goal: String, settings: Settings, choose: ChooseTarget?) async throws -> Route? {
        guard var command = Self.parse(goal) else { return nil }
        switch command {
        case .again:
            guard let last else { return nil }
            command = last
        case .littleMore:
            guard case .scroll(let direction, let amount)? = last else { return nil }
            command = .scroll(direction, max(1, amount / 2))
        default: break
        }
        let route: Route? = switch command {
        case .scroll(let direction, let amount): Route(action: .scroll(direction: direction, amount: amount))
        case .keys(let keys): Route(action: .keyCombo(keys))
        case .selectedApplication(let name, let url, let bundleID):
            Route(action: .openApp(name), selectedApplication: (url, bundleID))
        case .open(let name):
            settings.permits("open_app") ? resolveApp(name).map { Route(action: .openApp($0)) } : nil
        case .press(let label): settings.permits("press") ? try await press(label, choose: choose) : nil
        case .again, .littleMore: nil
        }
        guard let route, settings.permits(route.action.name) else { return nil }
        last = command
        return route
    }

    private func press(_ label: String, choose: ChooseTarget?) async throws -> Route? {
        guard let window = await frontWindow() else { return nil }
        func matches(_ name: String, allowPrefix: Bool = false) -> [Control] {
            Self.candidates(name, in: window.tree.descriptions, allowPrefix: allowPrefix)
        }
        // Try every literal title before interpreting "button" as a role.
        // A bare "button" after removing padding has no role-free target.
        var name = label
        var titles = [name]
        var hits = matches(name)
        for prefix in ["on ", "the "] where hits.isEmpty && name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            titles.append(name)
            hits = matches(name)
        }
        if hits.isEmpty, name.hasSuffix(" button") {
            for title in titles where hits.isEmpty {
                hits = matches(String(title.dropLast(7)))
            }
        }
        // Resolve explicit ordinals in the same order as the numbered prompt.
        if hits.isEmpty, let split = name.firstIndex(of: " "),
           let ordinal = ["first", "second", "third", "fourth", "fifth"].firstIndex(of: String(name[..<split])) {
            let title = String(name[name.index(after: split)...])
            hits = matches(title)
            if hits.isEmpty, title.hasSuffix(" button") { hits = matches(String(title.dropLast(7))) }
            guard hits.indices.contains(ordinal) else { return nil }
            return Route(action: .press(hits[ordinal].id), window: window)
        }
        if hits.isEmpty { hits = matches(name, allowPrefix: true) }
        guard let first = hits.first else { return nil }
        let id: String
        if hits.count == 1 {
            id = first.id
        } else {
            guard let choose else { return nil }
            let app = NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "App \(window.pid)"
            let choices = Self.choices(for: hits, app: app) { id in
                window.tree.elements[id].flatMap { AXReader.frame($0)?.origin }
            }
            guard let choice = await choose(choices), choices.contains(where: { $0.id == choice })
            else { throw CancellationError() }
            try Task.checkCancellation()
            guard let current = await frontWindow(), current.pid == window.pid,
                  CFEqual(current.window, window.window) else { throw AgentError.windowChanged }
            id = choice
        }
        return Route(action: .press(id), window: window)
    }

    // MARK: Parsing

    /// Apply the same single-command guard before interpreting a paraphrase.
    static func singleRequest(_ goal: String) -> String? {
        var text = goal.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Dictation and macOS text replacement end sentences with a typographic ellipsis.
        // It is never part of a control label or app name, so trim it at the edges.
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".!?\u{2026}"))
        var previous = ""
        while text != previous {
            previous = text
            text = text.trimmingCharacters(in: edges)
            for prefix in ["please ", "can you ", "could you ", "would you ", "will you "] where text.hasPrefix(prefix) {
                text.removeFirst(prefix.count)
            }
            for suffix in [", please", " please"] where text.hasSuffix(suffix) {
                text.removeLast(suffix.count)
            }
        }
        let words = text.split(separator: " ").map(String.init)
        guard let first = words.first, !text.contains(","), !text.contains(";"),
              !["don't", "dont", "never", "stop", "no", "not"].contains(first), !text.hasPrefix("do not "),
              !words.contains("and"), !words.contains("then") else { return nil }
        return text
    }

    static func parse(_ goal: String) -> Command? {
        guard let text = singleRequest(goal) else { return nil }
        switch text {
        case "again", "repeat": return .again
        case "a little more": return .littleMore
        default: break
        }
        if let keys = chords[text] { return .keys(keys) }
        let words = text.split(separator: " ").map(String.init)
        if words.first == "scroll", words.count >= 2, let direction = ScrollDirection(rawValue: words[1]) {
            switch words.dropFirst(2).joined(separator: " ") {
            case "": return .scroll(direction, scrollStep)
            case "a lot", "far": return .scroll(direction, scrollFar)
            default: return nil
            }
        }
        if let match = text.wholeMatch(of: /(?:tap|hit|press|click|select|choose) (.+)/) {
            return .press(String(match.1))
        }
        for prefix in ["open ", "launch ", "switch to "] where text.hasPrefix(prefix) {
            let argument = String(text.dropFirst(prefix.count))
            return argument.isEmpty ? nil : .open(argument)
        }
        return nil
    }

    // MARK: Resolution

    /// `singleRequest` straightens apostrophes, so labels such as AppKit's "Don’t Save" need the same.
    static func normalized(_ label: String) -> String {
        label.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// The canonical name of a running or installed app, matched case-insensitively.
    static func installedApp(_ name: String) -> String? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }) { return running.localizedName }
        for folder in MacExecutor.applicationFolders {
            let bundles = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if let bundle = bundles.first(where: { $0.caseInsensitiveCompare(name + ".app") == .orderedSame }) {
                return String(bundle.dropLast(4))
            }
        }
        return nil
    }
}

/// Plays one routed action, then finishes without calling a model.
@MainActor
final class LocalFastPathPlanner: Planner {
    private let action: Action
    let completion: String

    init(_ action: Action, routedByGemini: Bool = false) {
        self.action = action
        if case .openApp(let name) = action { completion = "Opened \(name)." }
        else if routedByGemini { completion = "Routed by Gemini Decision 2 and executed locally." }
        else { completion = "Handled locally without a model call." }
    }
    func next() async throws -> Action { action }
    func observe(_ result: ActionResult) {}
}
