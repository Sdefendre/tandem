import Foundation

/// With parallel calls disabled, advancing the index seals the previous call.
/// Never infer a boundary from a closing brace or the end of the connection.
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

    private var index = -1
    private var pending = Call()
    private(set) var finished = false
    private(set) var text = ""
    var completed: [Call] = []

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

        for part in choice.delta?.tool_calls ?? [] {
            guard part.index >= 0, part.type ?? "function" == "function" else { throw AgentError.invalidResponse }
            if part.index != index {
                guard part.index == index + 1 else { throw AgentError.invalidResponse }
                if index >= 0 { completed.append(pending) }
                pending = Call()
                index += 1
            }
            pending.id += part.id ?? ""
            pending.name += part.function?.name ?? ""
            pending.arguments += part.function?.arguments ?? ""
            guard pending.arguments.utf8.count <= Tool.maxArgumentBytes else { throw AgentError.invalidCall }
        }

        if let reason = choice.finish_reason {
            guard reason == "stop" || (reason == "tool_calls" && index >= 0)
            else { throw AgentError.invalidResponse }
            if index >= 0 { completed.append(pending) }
            finished = true
        }
        let fragment = choice.delta?.content
        text += fragment ?? ""
        return fragment
    }
}
