import Foundation

public struct Settings: Codable, Sendable, Equatable {
    public var baseURL = "http://127.0.0.1:18642/v1"
    public var model = "Qwen3-1.7B-Q4_K_M"
    public var instructions = ""
    public var maxSteps = 16
    public var timeoutSeconds = 120
    public var vision = false
    public var streaming = true
    public var allowedTools: Set<String>?

    func permits(_ name: String) -> Bool {
        if name == "done" { return true }
        if name == "screenshot" && !vision { return false }
        return allowedTools?.contains(name) ?? true
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try values.decode(String.self, forKey: .baseURL)
        model = try values.decode(String.self, forKey: .model)
        instructions = try values.decode(String.self, forKey: .instructions)
        maxSteps = try values.decode(Int.self, forKey: .maxSteps)
        timeoutSeconds = try values.decode(Int.self, forKey: .timeoutSeconds)
        vision = try values.decode(Bool.self, forKey: .vision)
        allowedTools = try values.decodeIfPresent(Set<String>.self, forKey: .allowedTools)
        // Early streaming builds saved the preference under "stream".
        enum LegacyKey: CodingKey { case stream }
        streaming = try values.decodeIfPresent(Bool.self, forKey: .streaming)
            ?? decoder.container(keyedBy: LegacyKey.self).decodeIfPresent(Bool.self, forKey: .stream)
            ?? true
    }
}

public enum ScrollDirection: String, Sendable, Equatable, CaseIterable {
    case up, down, left, right
}

public enum Action: Sendable, Equatable {
    case openFolder(String), createNote(String), openURL(String)
    case listApps, openApp(String), getUITree, press(String), setValue(id: String, value: String)
    case typeText(String), keyCombo(String), clickAt(x: Int, y: Int), scroll(direction: ScrollDirection, amount: Int)
    case screenshot
    case runAppleScript(String), wait(milliseconds: Int), done(String)

    public var name: String {
        switch self {
        case .openFolder: "open_folder"
        case .createNote: "create_note"
        case .openURL: "open_url"
        case .listApps: "list_apps"
        case .openApp: "open_app"
        case .getUITree: "get_ui_tree"
        case .press: "press"
        case .setValue: "set_value"
        case .typeText: "type_text"
        case .keyCombo: "key_combo"
        case .clickAt: "click_at"
        case .scroll: "scroll"
        case .screenshot: "screenshot"
        case .runAppleScript: "run_applescript"
        case .wait: "wait"
        case .done: "done"
        }
    }

    public var requiresForeground: Bool {
        switch self {
        case .getUITree, .press, .setValue, .typeText, .keyCombo, .clickAt, .scroll, .screenshot: true
        case .listApps, .openApp, .openURL, .openFolder, .createNote, .runAppleScript, .wait, .done: false
        }
    }

    /// UI actions whose result reports what changed in the front window.
    public var checksChanges: Bool {
        switch self {
        case .press, .setValue, .typeText, .keyCombo, .clickAt: true
        default: false
        }
    }

    // Only for the local UI. Never log arguments, observations or model output.
    public var detail: String {
        switch self {
        case .listApps, .getUITree, .screenshot: ""
        case .openFolder(let s), .createNote(let s), .openURL(let s): s
        case .openApp(let s), .press(let s), .typeText(let s), .keyCombo(let s),
             .runAppleScript(let s), .done(let s): s
        case .setValue(let id, let value): "\(id) → \(value)"
        case .clickAt(let x, let y): "(\(x), \(y))"
        case .scroll(let direction, let amount): "\(direction.rawValue) \(amount)"
        case .wait(let ms): "\(ms) ms"
        }
    }
}

/// What changed in the front window after a UI action.
public struct ChangeReport: Sendable, Equatable {
    /// Can name elements and quote values. Shared only under the get_ui_tree approval rule.
    public let summary: String
    /// Change counts and kinds only, never window text, so logs may record it.
    public let counts: String

    var withheld: ChangeReport {
        ChangeReport(summary: summary == counts ? counts : counts + "; text withheld pending approval", counts: counts)
    }
}

public struct ActionResult: Sendable {
    public let text: String
    public let image: Data?
    public let failed: Bool
    public let change: ChangeReport?

    public init(_ text: String, image: Data? = nil, failed: Bool = false, change: ChangeReport? = nil) {
        self.text = text
        self.image = image
        self.failed = failed
        self.change = change
    }
}

public enum ToolStatus: String, Sendable {
    case ok, failed, interrupted
}

public enum AgentEvent: Sendable {
    case firstToolDispatch(Duration, streaming: Bool)
    case assistantText(String) // incremental, local display only
    case call(Action)
    case confirmation(Action, String)
    /// Tool name, plus the change report the provider received. Log only its counts.
    case result(String, status: ToolStatus, change: ChangeReport? = nil)
    case finished(String)
    case stopped(String)
}

public typealias Trail = @MainActor (AgentEvent) -> Void
/// Asks the user to approve an action. The second argument is the reason, which can quote untrusted window
/// text. The third is a fixed notice that approval UIs must show on its own line, never inside the reason.
public typealias Approval = @MainActor (Action, String, String?) async -> Bool

@MainActor public protocol Planner {
    func next() async throws -> Action
    func observe(_ result: ActionResult)
}

@MainActor public protocol Executor {
    func context(for action: Action) -> String
    func execute(_ action: Action) async throws -> ActionResult
}

public enum Policy {
    public static let changeNotice = "Approving also shares the window text this step changes with the provider."

    /// A change report quotes window text, so it follows the get_ui_tree rule: it is shared only for a step
    /// the user reviews, with that tool allowed, and the review says so.
    public static func changeDisclosure(for action: Action, settings: Settings) -> String? {
        action.checksChanges && settings.permits("get_ui_tree") ? changeNotice : nil
    }

    public static func reason(for action: Action, context: String) -> String? {
        switch action {
        case .getUITree: return "Send accessible window text from \(context) to the configured provider?"
        case .openURL: return "Open this HTTPS address in Safari?"
        case .runAppleScript: return "Run an unrestricted AppleScript?"
        case .clickAt: return "Click a screen position with an unknown target?"
        case .screenshot: return "Send an image of the screen to the configured provider?"
        case .keyCombo(let keys):
            let safe = ["cmd+n", "cmd+shift+g", "cmd+option+l", "cmd+l", "tab", "left", "right", "up", "down"]
            if !safe.contains(keys.lowercased()) { return "Confirm shortcut in \(context)" }
        case .press, .setValue, .typeText:
            let risk = ["send", "delete", "trash", "remove", "buy", "pay", "purchase", "order",
                        "checkout", "check out", "submit", "post", "erase", "discard", "transfer"]
            if risk.contains(where: context.lowercased().contains) {
                return "Sensitive control in \(context)"
            }
            return "Allow changes in \(context)?"
        default: break // .scroll, like the safe arrow keys, needs no prompt.
        }
        return nil
    }
}
