import AppKit
import Observation
import TandemCore

/// Only the local catalog and a native file picker can produce launch destinations.
struct Destination: Codable, Hashable, Identifiable, Sendable {
    let url: URL
    let name: String
    let bundleID: String?
    var id: String { url.path }
    var tool: String { bundleID == nil ? "open_folder" : "open_app" }

    /// System apps whose bundles declare a package type other than APPL.
    private static let systemPackageTypes = ["com.apple.finder": "FNDR", "com.apple.Passwords": "XPC!"]

    static func read(_ location: URL, allowFolder: Bool = false) -> Self? {
        let url = location.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true else { return nil }
        if url.pathExtension.lowercased() == "app" {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
                  let type = bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
                  type == "APPL" || (type == systemPackageTypes[id] && url.path.hasPrefix("/System/"))
            else { return nil }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            return Self(url: url, name: name, bundleID: id)
        }
        guard allowFolder, values.isPackage != true else { return nil }
        return Self(url: url, name: url.lastPathComponent, bundleID: nil)
    }

    static func scan(extra: [URL]) -> [Self] {
        let manager = FileManager.default
        // Finder lives outside these folders. The enumerator skips Safari because
        // macOS marks its link in /Applications hidden.
        var urls = extra + [URL(filePath: "/System/Library/CoreServices/Finder.app"),
                            URL(filePath: "/Applications/Safari.app")]
        for root in [URL(filePath: "/Applications"), URL(filePath: "/System/Applications"),
                     manager.homeDirectoryForCurrentUser.appending(path: "Applications"),
                     URL(filePath: "/System/Library/CoreServices/Applications")] {
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: [.isPackageKey],
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files where url.pathExtension.lowercased() == "app" {
                files.skipDescendants()
                urls.append(url)
            }
        }
        var seen = Set<String>()
        return urls.compactMap { read($0) }.filter { seen.insert($0.id).inserted }
    }
}

struct Routine: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var steps: [Destination] = []
}

enum QuickAction {
    case show(clips: Bool)
    case app(Destination), choose([Destination]), routine(Routine), folder(String)
    case paste(UUID), answer(String), unavailable(String)
}

@MainActor @Observable
final class Launcher {
    private let defaults: UserDefaults
    private(set) var apps: [Destination] = []
    private(set) var routines: [Routine]
    private(set) var favorites: Set<String>
    private(set) var uses: [String: Int]
    private var added: [URL]
    private(set) var scanning = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    let clips: ClipHistory
    var selection = 0
    var visible = false
    var showingClips = false
    var query = ""

    init(defaults: UserDefaults, apps: [Destination] = [], board: NSPasteboard = .general) {
        self.defaults = defaults
        self.apps = apps
        clips = ClipHistory(defaults: defaults, board: board)
        favorites = Set(defaults.stringArray(forKey: "launcher.favorites") ?? [])
        uses = defaults.dictionary(forKey: "launcher.uses") as? [String: Int] ?? [:]
        routines = defaults.data(forKey: "launcher.routines")
            .flatMap { try? JSONDecoder().decode([Routine].self, from: $0) } ?? []
        added = defaults.stringArray(forKey: "launcher.added")?.map { URL(filePath: $0) } ?? []
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        let extra = added + NSWorkspace.shared.runningApplications.compactMap {
            $0.activationPolicy == .regular ? $0.bundleURL : nil
        }
        scanTask = Task {
            let results = await Task.detached(priority: .userInitiated) { Destination.scan(extra: extra) }.value
            let extraApps = apps.filter { added.contains($0.url) && !extra.contains($0.url) }
            apps = results.filter { $0.bundleID != Bundle.main.bundleIdentifier } + extraApps.filter { !results.contains($0) }
            scanning = false
        }
    }

    func add(_ app: Destination) {
        guard app.bundleID != nil, !added.contains(app.url) else { return }
        added.append(app.url)
        defaults.set(added.map(\.path), forKey: "launcher.added")
        if !apps.contains(app) { apps.append(app) }
    }

    func toggleFavorite(_ app: Destination) {
        if !favorites.insert(app.id).inserted { favorites.remove(app.id) }
        defaults.set(Array(favorites), forKey: "launcher.favorites")
    }

    func opened(_ app: Destination) {
        uses[app.id] = min(uses[app.id, default: 0], 9999) + 1
        defaults.set(uses, forKey: "launcher.uses")
    }

    func resetRanking() {
        uses.removeAll()
        defaults.removeObject(forKey: "launcher.uses")
    }

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func score(_ name: String, query: String) -> Int {
        if query.isEmpty { return 1 }
        let title = key(name)
        if title == query { return 5 }
        if title.hasPrefix(query) { return 4 }
        if title.contains(query) { return 3 }
        var rest = title[...]
        for ch in query where !ch.isWhitespace {
            guard let i = rest.firstIndex(of: ch) else { return 0 }
            rest = rest[rest.index(after: i)...]
        }
        return 2
    }

    func ranked(_ search: String) -> [Destination] {
        let key = Self.key(search)
        return apps.compactMap { app -> (Destination, Int)? in
            let score = max(Self.score(app.name, query: key),
                            Self.score(app.url.deletingPathExtension().lastPathComponent, query: key))
            return score > 0 ? (app, score) : nil
        }.sorted { a, b in
            if a.1 == 5 || b.1 == 5, a.1 != b.1 { return a.1 > b.1 }
            let fa = favorites.contains(a.0.id), fb = favorites.contains(b.0.id)
            if fa != fb { return fa }
            if a.1 != b.1 { return a.1 > b.1 }
            let ua = uses[a.0.id, default: 0], ub = uses[b.0.id, default: 0]
            if ua != ub { return ua > ub }
            if a.0.name == b.0.name { return a.0.id < b.0.id }
            return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
        }.map(\.0)
    }

    func save(_ draft: Routine) -> Bool {
        let key = Self.key(draft.name)
        guard !key.isEmpty, key.count <= 48, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
              (1...12).contains(draft.steps.count), !routines.contains(where: {
                  $0.id != draft.id && Self.key($0.name) == key
              }) else { return false }
        var routine = draft
        routine.name = draft.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        routines.removeAll { $0.id == draft.id }
        routines.append(routine)
        persistRoutines()
        return true
    }

    func remove(_ id: UUID) {
        routines.removeAll { $0.id == id }
        persistRoutines()
    }

    private func persistRoutines() {
        defaults.set(try? JSONEncoder().encode(routines), forKey: "launcher.routines")
    }

    func show(clips: Bool = false) {
        selection = 0
        query = ""
        showingClips = clips
        visible = true
        if !clips { refresh() }
    }

    func close() {
        visible = false
        query = ""
        showingClips = false
    }

    /// Matching happens before provider lookup. Partial matches always need an explicit selection.
    func match(_ request: String, settings: AgentSettings) async -> QuickAction? {
        var text = Self.key(request)
        while let last = text.last, "?!., ".contains(last) { text.removeLast() }
        if let result = QuickMath.evaluate(text) { return .answer(result) }
        if let position = ClipHistory.position(text) { return clips.command(position) }
        if ["show launcher", "open launcher", "show clipboard history", "open clipboard history"].contains(text) {
            return .show(clips: text.hasSuffix("history"))
        }
        if let routine = routines.first(where: {
            let name = Self.key($0.name)
            return text == "start " + name || text == "run " + name || text == "run routine " + name
        }) { return .routine(routine) }
        if text.hasPrefix("run routine ") { return .unavailable("No matching routine. Check Launcher settings.") }
        guard let name = LocalLaunchRouter.requestedName(request), !name.isEmpty else { return nil }
        if ["desktop", "downloads", "documents", "home"].contains(name) { return .folder(name) }
        guard settings.permits("open_app"), name.count <= 80,
              !name.contains(where: { "/\\:;,\n".contains($0) })
        else { return nil }
        await scanTask?.value
        guard !Task.isCancelled else { return .unavailable("Stopped.") }
        let results = ranked(name)
        let exact = results.filter {
            Self.key($0.name) == name || Self.key($0.url.deletingPathExtension().lastPathComponent) == name
        }
        if exact.count == 1 { return .app(exact[0]) }
        if exact.count > 1 { return .choose(exact) }
        guard name.count >= 2, !results.isEmpty,
              !name.split(separator: " ").contains(where: { ["and", "then", "with", "in", "from"].contains($0) }),
              !name.contains(" ") || results.contains(where: { Self.key($0.name).contains(name) })
              || name.split(separator: " ").first.map({ $0.count <= 2 }) == true else { return nil }
        return .choose(Array(results.prefix(8)))
    }
}
