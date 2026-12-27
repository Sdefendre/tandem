import Foundation

public struct LiveVisionOptions: Codable, Sendable, Equatable {
    public var fps = 2
    public var maxEdge = 768
    public var threshold = 8
    public var jpegQuality = 0.75

    public init() {}

    public var isValid: Bool {
        (1...10).contains(fps) && (64...4096).contains(maxEdge)
            && (1...255).contains(threshold) && (0...1).contains(jpegQuality)
    }
}

public struct Settings: Codable, Sendable, Equatable {
    public var baseURL = "http://127.0.0.1:18642/v1"
    public var model = "Qwen3-1.7B-Q4_K_M"
    public var instructions = ""
    public var maxSteps = 16
    public var timeoutSeconds = 120
    public var vision = false
    /// Opt-in, read-only capture of one inspected window for a loopback-only provider.
    public var liveVision = false
    public var liveOptions = LiveVisionOptions()
    public var streaming = true
    public var speakReplies = false
    public var allowedTools: Set<String>?

    package static let readOnlyTools: Set<String> = [
        "list_apps", "get_ui_tree", "wait", "screenshot", "highlight", "annotate", "clear_annotations"
    ]

    package func permits(_ name: String) -> Bool {
        if name == "done" { return true }
        if liveVision && !Self.readOnlyTools.contains(name) { return false }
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
        speakReplies = try values.decodeIfPresent(Bool.self, forKey: .speakReplies) ?? false
        liveVision = try values.decodeIfPresent(Bool.self, forKey: .liveVision) ?? false
        liveOptions = try values.decodeIfPresent(LiveVisionOptions.self, forKey: .liveOptions) ?? LiveVisionOptions()
    }

    func provider() throws -> ProviderEndpoint {
        guard let provider = ProviderEndpoint(baseURL) else { throw AgentError.invalidEndpoint }
        if liveVision {
            guard provider.isLoopback else { throw AgentError.remoteVision }
            guard permits("screenshot"), permits("get_ui_tree"), liveOptions.isValid else {
                throw AgentError.invalidVision
            }
        }
        return provider
    }
}

public enum ScrollDirection: String, Sendable, Equatable, CaseIterable {
    case up, down, left, right
}

public enum Action: Sendable, Equatable {
    case openFolder(String), createNote(String), openURL(String)
    case listApps, openApp(String), getUITree, press(String), setValue(id: String, value: String)
    case typeText(String), keyCombo(String), clickAt(x: Int, y: Int)
    case scroll(direction: ScrollDirection, amount: Int, id: String? = nil)
    case highlight(String), screenshot
    case annotate([AnnotationRequest], replace: Bool = false), clearAnnotations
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
        case .highlight: "highlight"
        case .annotate: "annotate"
        case .clearAnnotations: "clear_annotations"
        case .scroll: "scroll"
        case .screenshot: "screenshot"
        case .runAppleScript: "run_applescript"
        case .wait: "wait"
        case .done: "done"
        }
    }

    public var requiresForeground: Bool {
        switch self {
        case .getUITree, .press, .setValue, .typeText, .keyCombo, .clickAt, .scroll, .highlight, .screenshot: true
        case .annotate(let requests, _):
            requests.contains { if case .positioned = $0 { false } else { true } }
        case .listApps, .openApp, .openURL, .openFolder, .createNote, .runAppleScript, .wait, .done, .clearAnnotations: false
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
        case .listApps, .getUITree, .screenshot, .clearAnnotations: ""
        case .annotate(let marks, let replace): "\(replace ? "Replace with" : "Add") \(marks.count) \(marks.count == 1 ? "mark" : "marks")"
        case .openFolder(let s), .createNote(let s), .openURL(let s): s
        case .openApp(let s), .press(let s), .typeText(let s), .keyCombo(let s),
             .runAppleScript(let s), .done(let s): s
        case .highlight(let id): id
        case .setValue(let id, let value): "\(id) → \(value)"
        case .clickAt(let x, let y): "(\(x), \(y))"
        case .scroll(let direction, let amount, let id):
            "\(direction.rawValue) \(amount)" + (id.map { " in \($0)" } ?? "")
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
    /// True only when UIDiff found at least one difference, even if its text is withheld.
    let hasChanges: Bool

    var withheld: ChangeReport {
        ChangeReport(summary: hasChanges ? counts + "; text withheld pending approval" : counts,
                     counts: counts, hasChanges: hasChanges)
    }
}

public struct ActionResult: Sendable {
    public let text: String
    public var image: Data? { screenshot?.jpeg ?? otherImage }
    private let otherImage: Data?
    private(set) var screenshot: SecretRedactor.Screenshot?
    public let failed: Bool
    public let change: ChangeReport?
    /// A verified switch between processes is independent of window text and UI diffs.
    private(set) var switchedApplication = false

    public init(_ text: String, image: Data? = nil, failed: Bool = false, change: ChangeReport? = nil) {
        self.text = text
        self.otherImage = image
        self.failed = failed
        self.change = change
    }

    init(_ text: String, screenshot: SecretRedactor.Screenshot) {
        self.init(text)
        self.screenshot = screenshot
    }

    init(frontmostApp name: String, pid: pid_t, previousPID: pid_t?) {
        self.init("Verified frontmost: " + name)
        if let previousPID { switchedApplication = previousPID != pid }
    }
}

public enum ToolStatus: String, Sendable {
    case ok, failed, interrupted, denied, cancelled, skipped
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
    /// A spoken correction reached the planner in a request that succeeded.
    case corrected(String)
    /// The user moved the pointer during agent pointer motion. A `stopped` event follows.
    case tookOver

    /// The stop reason when the user moved the pointer during agent pointer motion.
    public static let takeoverReason = "You took control. Check the last action before continuing."
}

public typealias Trail = @MainActor (AgentEvent) -> Void
/// Asks the user to approve an action. The second argument is the reason, which can quote untrusted window
/// text. The third is a fixed notice that approval UIs must show on its own line, never inside the reason.
public typealias Approval = @MainActor (Action, String, String?) async -> Bool

@MainActor public protocol Planner {
    func next() async throws -> Action
    func observe(_ result: ActionResult)
    /// Whether this request explicitly asked Tandem to carry out a desktop action.
    var requiresObservedAction: Bool { get }
    /// How many times the request or its corrections explicitly asked for a desktop action.
    var executionRequests: Int { get }
    /// A clarification or an honest blocker may conclude an execution request before an action runs.
    func allowsCompletionWithoutAction(_ summary: String) -> Bool
    /// Adds a user correction to the running request. Returns false when this planner cannot revise its plan.
    func correct(_ text: String) -> Bool
}

public extension Planner {
    var requiresObservedAction: Bool { false }
    var executionRequests: Int { 0 }
    func allowsCompletionWithoutAction(_ summary: String) -> Bool { true }
    func correct(_ text: String) -> Bool { false }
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
        case .clickAt: return "Click a screen position with an unknown target? Front app: \(context)"
        case .screenshot: return "Send an image of the screen to the configured provider? Front app: \(context)"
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
