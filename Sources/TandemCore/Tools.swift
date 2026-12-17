import Foundation

enum AgentError: Error, Equatable, LocalizedError {
    case invalidCall, invalidEndpoint, invalidResponse, http(Int), network, stepLimit
    case remoteVision, invalidVision
    case recordingDenied, windowChanged, captureFailed, frameTimeout
    case declined, invalidBenchmarkResponse, takeover, pointerUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidCall: "Invalid tool or arguments."
        case .remoteVision: "Live vision requires a loopback provider."
        case .invalidVision: "Live vision requires vision, get_ui_tree, screenshot and valid capture settings."
        case .recordingDenied: "Screen Recording permission required."
        case .windowChanged: "Cannot uniquely identify the inspected window. Inspect the front window again."
        case .captureFailed: "Live window capture failed."
        case .frameTimeout: "No fresh complete window frame arrived."
        case .declined: "Approval declined."
        case .takeover: AgentEvent.takeoverReason
        case .pointerUnavailable: "Couldn't read the pointer position. Check the target before retrying."
        case .invalidBenchmarkResponse: "The benchmark expected one nonempty model answer."
        case .invalidEndpoint: "Use an HTTPS base URL or a loopback HTTP URL without credentials or query parameters."
        case .invalidResponse: "Expected exactly one tool call. Check the model's tool support."
        case .http(let status): "Provider returned HTTP \(status). Check the endpoint, model and API key."
        case .network: "Could not reach the model provider."
        case .stepLimit: "Step limit reached."
        }
    }
}

struct Tool {
    let name: String
    let description: String
    let fields: [String: String]

    init(_ name: String, _ description: String, _ fields: [String: String] = [:]) {
        self.name = name
        self.description = description
        self.fields = fields
    }

    static let all = [
        Tool("open_folder", "Show Downloads, Desktop, Documents or Home in Finder.", ["folder": "string"]),
        Tool("create_note", "Create a new temporary plain text file and reveal it in Finder.", ["text": "string"]),
        Tool("open_url", "Open an HTTPS URL in Safari after review.", ["url": "string"]),
        Tool("list_apps", "List running regular applications."),
        Tool("open_app", "Launch or activate an installed application by name.", ["name": "string"]),
        Tool("get_ui_tree", "Inspect the front window. Use the newest element IDs only."),
        Tool("press", "Press a control by Accessibility ID.", ["id": "string"]),
        Tool("set_value", "Replace an editable value.", ["id": "string", "value": "string"]),
        Tool("type_text", "Type literal text into the focused field.", ["text": "string"]),
        Tool("key_combo", "One US shortcut, e.g. cmd+n, cmd+shift+g, return.", ["keys": "string"]),
        Tool("click_at", "Fallback click in global screen points.", ["x": "integer", "y": "integer"]),
        Tool("highlight", "Point to a recently inspected accessibility element without clicking or changing anything.", ["id": "string"]),
        Tool("screenshot", "Inspect main display only when the UI tree is insufficient."),
        Tool("run_applescript", "Run AppleScript with approval. Never use a shell.", ["script": "string"]),
        Tool("wait", "Pause for 1 to 5000 milliseconds.", ["milliseconds": "integer"]),
        Tool("done", "Report the observed result, or explain the blocker.", ["message": "string"])
    ]

    var schema: [String: Any] {
        let parameters: [String: Any] = [
            "type": "object", "properties": fields.mapValues { ["type": $0] },
            "required": fields.keys.sorted(), "additionalProperties": false
        ]
        return ["type": "function", "function": ["name": name, "description": description, "parameters": parameters]]
    }

    static func decode(name: String, arguments: String) throws -> Action {
        guard arguments.utf8.count <= 16_384,
              let tool = all.first(where: { $0.name == name }),
              let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any],
              Set(object.keys) == Set(tool.fields.keys) else { throw AgentError.invalidCall }

        func string(_ key: String) throws -> String {
            guard let value = object[key] as? String, !value.utf8.contains(0) else { throw AgentError.invalidCall }
            return value
        }
        func integer(_ key: String) throws -> Int {
            guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = number as? Int, (-100_000...100_000).contains(value) else { throw AgentError.invalidCall }
            return value
        }
        switch name {
        case "open_folder": return .openFolder(try string("folder"))
        case "create_note": return .createNote(try string("text"))
        case "open_url": return .openURL(try string("url"))
        case "list_apps": return .listApps
        case "open_app": return .openApp(try string("name"))
        case "get_ui_tree": return .getUITree
        case "press": return .press(try string("id"))
        case "set_value": return try .setValue(id: string("id"), value: string("value"))
        case "type_text": return .typeText(try string("text"))
        case "key_combo": return .keyCombo(try string("keys"))
        case "click_at": return try .clickAt(x: integer("x"), y: integer("y"))
        case "highlight": return .highlight(try string("id"))
        case "screenshot": return .screenshot
        case "run_applescript": return .runAppleScript(try string("script"))
        case "wait":
            let ms = try integer("milliseconds")
            guard (1...5000).contains(ms) else { throw AgentError.invalidCall }
            return .wait(milliseconds: ms)
        case "done": return .done(try string("message"))
        default: throw AgentError.invalidCall
        }
    }
}
