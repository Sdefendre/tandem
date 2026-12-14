import AppKit

@MainActor
enum WorkspaceActions {
    static func run(_ action: Action) async throws -> ActionResult {
        let workspace = NSWorkspace.shared
        let manager = FileManager.default
        let finder = "com.apple.finder"
        var target = finder
        let observation: String
        try Task.checkCancellation()
        switch action {
        case .openFolder(let name):
            let folder: URL
            switch name.lowercased() {
            case "downloads", "~/downloads": folder = .downloadsDirectory
            case "desktop", "~/desktop": folder = .desktopDirectory
            case "documents", "~/documents": folder = .documentsDirectory
            case "home", "~": folder = manager.homeDirectoryForCurrentUser
            default: return ActionResult("Unknown standard folder.", failed: true)
            }
            guard workspace.selectFile(nil, inFileViewerRootedAtPath: folder.path) else {
                return ActionResult("Finder did not accept the folder.", failed: true)
            }
            observation = "Finder accepted the requested folder."
        case .createNote(let text):
            do {
                let note = try createNote(text, in: manager.temporaryDirectory)
                try Task.checkCancellation()
                workspace.activateFileViewerSelecting([note])
                return ActionResult("Created and verified UTF-8 text in temporary file \(note.lastPathComponent). Requested Finder reveal. Do not repeat.")
            } catch {
                try Task.checkCancellation()
                return ActionResult("Could not create and verify the note.", failed: true)
            }
        case .openURL(let value):
            target = "com.apple.Safari"
            guard let url = URL(string: value), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil,
                  let safari = workspace.urlForApplication(withBundleIdentifier: target) else {
                return ActionResult("Use an HTTPS address without credentials. Safari must be installed.", failed: true)
            }
            do {
                _ = try await workspace.open([url], withApplicationAt: safari, configuration: .init())
                observation = "Safari accepted the URL. Page contents have not been verified."
            } catch {
                try Task.checkCancellation()
                return ActionResult("Safari could not open the URL.", failed: true)
            }
        default: throw AgentError.invalidCall
        }
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            if workspace.frontmostApplication?.bundleIdentifier == target {
                return ActionResult(observation + " Frontmost app verified.")
            }
        }
        return ActionResult(observation + " Could not verify focus.", failed: true)
    }

    // Never accept a model-supplied path or replace an existing file.
    static func createNote(_ text: String, in directory: URL) throws -> URL {
        let file = directory.appending(path: "Tandem-\(UUID().uuidString).txt")
        let bytes = Data(text.utf8)
        try bytes.write(to: file, options: .withoutOverwriting)
        guard try Data(contentsOf: file) == bytes else { throw CocoaError(.fileReadCorruptFile) }
        return file
    }
}
