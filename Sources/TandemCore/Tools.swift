import Foundation

enum AgentError: Error, Equatable, LocalizedError {
    case invalidCall, invalidEndpoint, invalidResponse, invalidStream, http(Int), network, stepLimit, secretInModel
    case remoteVision, invalidVision, providerSetup
    case recordingDenied, windowChanged, captureFailed, frameTimeout
    case declined, invalidBenchmarkResponse, takeover, pointerUnavailable
    case invalidAnnotation(String)
    var errorDescription: String? {
        switch self {
        case .invalidCall: "Invalid tool or arguments."
        case .invalidAnnotation(let message): message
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
        case .providerSetup: "Check the provider settings before running this request."
        case .invalidEndpoint: "Use an HTTPS base URL or a loopback HTTP URL without credentials or query parameters."
        case .invalidResponse: "Expected exactly one tool call. Check the model's tool support."
        case .invalidStream: "Invalid or incomplete event stream from the model provider."
        case .http(401): "Provider authentication failed (HTTP 401). Check the API key for this endpoint."
        case .http(429): "Provider rate limit or quota reached (HTTP 429). Wait before retrying or check your quota."
        case .http(let status): "Provider returned HTTP \(status). Check the endpoint, model and API key."
        case .network: "Could not reach the model provider."
        case .stepLimit: "Step limit reached."
        case .secretInModel: "The model name looks like a secret, so it was not sent. Check the model setting."
        }
    }
}

package struct Tool {
    package let name: String
    let description: String
    let fields: [String: String]
    package var requiredArguments: [String] { fields.keys.sorted() }

    init(_ name: String, _ description: String, _ fields: [String: String] = [:]) {
        self.name = name
        self.description = description
        self.fields = fields
    }

    package static let all = [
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
        Tool("click_at", "Fallback click in global screen points. Requires a fresh get_ui_tree after any change or scroll.", ["x": "integer", "y": "integer"]),
        Tool("highlight", "Point to a recently inspected accessibility element without clicking or changing anything.", ["id": "string"]),
        Tool("annotate", "Add marks until cleared or the run ends. Use a recent element id or global x,y in points "
             + "(primary top left, y down). Coordinate circles need width,height. Arrows start at from_x,from_y "
             + "(optional for IDs). Labels require text. Set replace to discard prior marks.", ["marks": "array"]),
        Tool("clear_annotations", "Remove all teaching marks without changing the desktop."),
        Tool("scroll", "Scroll up, down, left or right by 1 to 50 lines. For a specific pane, supply its "
             + "AXScrollArea id from the latest get_ui_tree. Omit id for ordinary front-window scrolling.",
             ["direction": "string", "amount": "integer"]),
        Tool("screenshot", "Inspect main display only when the UI tree is insufficient."),
        Tool("run_applescript", "Run AppleScript with approval. Never use a shell.", ["script": "string"]),
        Tool("wait", "Pause for 1 to 5000 milliseconds.", ["milliseconds": "integer"]),
        Tool("done", "Report the observed result, or explain the blocker.", ["message": "string"])
    ]

    var schema: [String: Any] {
        var parameters: [String: Any] = [
            "type": "object", "properties": fields.mapValues { ["type": $0] },
            "required": requiredArguments, "additionalProperties": false
        ]
        if name == "annotate" { parameters["properties"] = Self.annotationProperties }
        if name == "scroll" {
            var properties = fields.mapValues { ["type": $0] }
            properties["id"] = ["type": "string", "pattern": "^e[1-9][0-9]{0,5}$"]
            parameters["properties"] = properties
        }
        return ["type": "function", "function": ["name": name, "description": description, "parameters": parameters]]
    }

    static let maxArgumentBytes = 16_384

    /// Well-typed arguments that violate a tool's constraints. Messages contain
    /// only fixed guidance, never values supplied by a caller.
    struct InvalidValue: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func decode(name: String, arguments: String) throws -> Action {
        do { return try validatedAction(name: name, arguments: arguments) }
        catch let error as InvalidValue where name == "annotate" { throw AgentError.invalidAnnotation(error.message) }
        catch is InvalidValue { throw AgentError.invalidCall }
    }

    static func validatedAction(name: String, arguments: String) throws -> Action {
        guard arguments.utf8.count <= maxArgumentBytes else {
            throw InvalidValue("Tool arguments must fit in \(maxArgumentBytes) bytes.")
        }
        let data = Data(arguments.utf8)
        guard !data.hasTrailingJSONComma, let tool = all.first(where: { $0.name == name }),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AgentError.invalidCall }
        if name == "annotate" { return try annotations(object) }
        var keys = Set(object.keys)
        if name == "scroll" { keys.remove("id") }
        guard keys == Set(tool.fields.keys) else { throw AgentError.invalidCall }

        func string(_ key: String) throws -> String {
            guard let value = object[key] as? String else { throw AgentError.invalidCall }
            guard !value.utf8.contains(0) else { throw InvalidValue("\(key) cannot contain NUL characters.") }
            return value
        }
        func integer(_ key: String, in range: ClosedRange<Int> = -100_000...100_000) throws -> Int {
            guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.rounded() == number.doubleValue else { throw AgentError.invalidCall }
            guard let value = number as? Int, range.contains(value) else {
                throw InvalidValue("\(key) must be between \(range.lowerBound) and \(range.upperBound).")
            }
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
        case "clear_annotations": return .clearAnnotations
        case "scroll":
            guard let direction = ScrollDirection(rawValue: try string("direction")) else {
                throw InvalidValue("Use up, down, left or right for direction.")
            }
            let id = try object["id"] == nil ? nil : string("id")
            if let id, id.wholeMatch(of: /e[1-9][0-9]{0,5}/) == nil {
                throw InvalidValue("Use a recent AXScrollArea id such as e2.")
            }
            return try .scroll(direction: direction, amount: integer("amount", in: 1...50), id: id)
        case "screenshot": return .screenshot
        case "run_applescript": return .runAppleScript(try string("script"))
        case "wait": return .wait(milliseconds: try integer("milliseconds", in: 1...5000))
        case "done": return .done(try string("message"))
        default: throw AgentError.invalidCall
        }
    }
}

extension Data {
    // JSONDecoder and JSONSerialization both accept trailing commas. Ignore
    // punctuation inside quoted strings, including escaped tool arguments.
    var hasTrailingJSONComma: Bool {
        var quoted = false, escaped = false, afterComma = false
        for byte in self {
            if quoted {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
            } else if byte > 0x20 {
                if afterComma && (byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")) { return true }
                quoted = byte == UInt8(ascii: "\"")
                afterComma = byte == UInt8(ascii: ",")
            }
        }
        return false
    }
}
