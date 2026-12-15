import Foundation

/// One response may contain at most one call. Only a successful finish
/// makes it available for policy review.
struct ChatStream {
    struct Call {
        var id = ""
        var name = ""
        var arguments = ""

        func decode() throws -> Action {
            guard !id.isEmpty else { throw AgentError.invalidResponse }
            return try Tool.decode(name: name, arguments: arguments)
        }

        var message: [String: Any] {
            ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]]
        }
    }

    private struct Chunk: Decodable {
        let choices: [Choice]

        struct Choice: Decodable {
            let index: Int?
            let delta: Delta?
            let finish_reason: String?
        }

        struct Delta: Decodable {
            let role, content: String?
            let tool_calls: [Part]?
        }

        struct Part: Decodable {
            let index: Int
            let id, type: String?
            let function: Function?
        }

        struct Function: Decodable {
            let name, arguments: String?
        }
    }

    private var pending: Call?
    private(set) var finished = false
    private(set) var text = ""
    var completed: Call? { finished ? pending : nil }

    /// Returns only new assistant text. A terminal finish reason is sufficient
    /// for dispatch, even if the server delays [DONE] or keeps the socket open.
    mutating func consume(_ line: String) throws -> String? {
        if line.isEmpty || line.hasPrefix(":") { return nil }
        guard line.hasPrefix("data:") else { throw AgentError.invalidResponse }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]", finished { return nil }
        let data = Data(payload.utf8)
        guard !finished, !data.hasTrailingJSONComma, let chunk = try? JSONDecoder().decode(Chunk.self, from: data),
              chunk.choices.count == 1, let choice = chunk.choices.first,
              choice.index ?? 0 == 0, choice.delta?.role ?? "assistant" == "assistant",
              choice.delta != nil || choice.finish_reason != nil else { throw AgentError.invalidResponse }

        // Validate the entire frame against a copy before committing any fields.
        var candidate = pending
        if let parts = choice.delta?.tool_calls, !parts.isEmpty {
            guard parts.count == 1, let part = parts.first, part.index == 0,
                  part.type ?? "function" == "function" else { throw AgentError.invalidResponse }
            var call = pending ?? Call()
            if let id = part.id, !id.isEmpty {
                guard call.id.isEmpty || call.id == id else { throw AgentError.invalidResponse }
                call.id = id
            }
            if let name = part.function?.name, !name.isEmpty, name != call.name {
                guard call.arguments.isEmpty else { throw AgentError.invalidResponse }
                call.name += name
            }
            call.arguments += part.function?.arguments ?? ""
            guard call.arguments.utf8.count <= Tool.maxArgumentBytes else { throw AgentError.invalidCall }
            candidate = call
        }
        if let reason = choice.finish_reason {
            guard reason == "stop" || (reason == "tool_calls" && candidate != nil)
            else { throw AgentError.invalidResponse }
        }
        pending = candidate
        finished = choice.finish_reason != nil
        let fragment = choice.delta?.content
        text += fragment ?? ""
        return fragment
    }
}
