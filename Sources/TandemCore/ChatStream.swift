import Foundation

/// One Chat Completions choice. The wire index, never arrival order, determines execution order.
struct ChatStream {
    struct Call: Equatable {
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
            let delta, message: Delta?
            let finish_reason: String?
            let unfinishedSnapshot: Bool

            enum CodingKeys: CodingKey { case index, delta, message, finish_reason }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                index = try fields.decodeIfPresent(Int.self, forKey: .index)
                delta = try fields.decodeIfPresent(Delta.self, forKey: .delta)
                message = try fields.decodeIfPresent(Delta.self, forKey: .message)
                finish_reason = try fields.decodeIfPresent(String.self, forKey: .finish_reason)
                // A missing reason is allowed for providers returning a complete message.
                unfinishedSnapshot = message != nil && fields.contains(.finish_reason) && finish_reason == nil
            }
        }

        struct Delta: Decodable {
            let role, content: String?
            let tool_calls: [Part]?
        }

        struct Part: Decodable {
            let index: Int?
            let id, type: String?
            let function: Function?
        }

        struct Function: Decodable {
            let name, arguments: String?
        }
    }

    static let maximumTextBytes = 1 << 20
    private var calls = [Int: Call]()
    private(set) var issued = 0
    private(set) var finished = false
    private(set) var text = ""
    var count: Int { calls.count }

    /// Never put arbitrary provider strings or partial arguments into the trail.
    var remainingNames: [String] {
        calls.keys.sorted().filter { $0 >= issued }.map { index in
            let name = calls[index]?.name
            return Tool.all.first { $0.name == name }?.name ?? "tool"
        }
    }

    // A JSON prefix alone is not a boundary. Chat Completions deltas have no
    // per-call finish flag. A following index seals a complete object, never
    // an incomplete one. The last call needs a successful terminal frame.
    mutating func takeReady(validating validate: (Call, Action) throws -> Void = { _, _ in }) throws
        -> (call: Call, action: Action)? {
        guard let call = calls[issued] else { return nil }
        if !finished {
            guard let next = calls[issued + 1], !next.id.isEmpty || !next.name.isEmpty,
                  !call.id.isEmpty, !call.name.isEmpty,
                  call.arguments.utf8.last(where: { $0 > 0x20 }) == UInt8(ascii: "}"),
                  (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is [String: Any]
            else { return nil }
        }
        let action = try call.decode()
        try validate(call, action)
        issued += 1
        return (call, action)
    }

    mutating func consume(_ payload: String) throws -> String? {
        if payload == "[DONE]", finished { return nil }
        return try consume(Data(payload.utf8), buffered: false)
    }

    /// Some providers answer stream requests with a single ordinary JSON message.
    mutating func consume(_ data: Data, buffered: Bool) throws -> String? {
        guard !finished, !data.hasTrailingJSONComma, let chunk = try? JSONDecoder().decode(Chunk.self, from: data)
        else { throw buffered ? AgentError.invalidResponse : AgentError.invalidStream }
        if chunk.choices.isEmpty && !buffered { return nil } // e.g. Azure prompt filters
        guard chunk.choices.count == 1, let choice = chunk.choices.first, choice.index ?? 0 == 0, !choice.unfinishedSnapshot,
              choice.message == nil || (choice.delta?.tool_calls == nil && choice.delta?.content == nil &&
                  (choice.delta?.role ?? "assistant") == "assistant") else { throw AgentError.invalidResponse }
        let snapshot = choice.message != nil
        let body = choice.message ?? choice.delta
        guard snapshot ? body?.role == "assistant" : !buffered && (body?.role ?? "assistant") == "assistant",
              body != nil || choice.finish_reason != nil else { throw AgentError.invalidResponse }

        // Validate the entire frame against a copy before committing any fields.
        var candidate = snapshot ? [:] : calls
        var seen = Set<Int>()
        for (offset, part) in (body?.tool_calls ?? []).enumerated() {
            guard let index = part.index ?? (snapshot ? offset : nil),
                  (0..<100).contains(index), seen.insert(index).inserted,
                  part.type == "function" || (!snapshot && part.type == nil),
                  part.id?.isEmpty == false || part.function?.name?.isEmpty == false || part.function?.arguments != nil else { throw AgentError.invalidResponse }
            var call = candidate[index] ?? Call()
            if let id = part.id, !id.isEmpty {
                guard call.id.isEmpty || call.id == id else { throw AgentError.invalidResponse }
                call.id = id
            }
            if let name = part.function?.name, !name.isEmpty, name != call.name {
                guard call.arguments.isEmpty else { throw AgentError.invalidResponse }
                call.name += name
            }
            call.arguments += part.function?.arguments ?? ""
            guard call.arguments.utf8.count <= Tool.maxArgumentBytes, call.id.utf8.count <= 1024,
                  call.name.utf8.count <= 128 else { throw AgentError.invalidCall }
            if index < issued {
                guard let old = calls[index], call.id == old.id, call.name == old.name,
                      call.arguments.utf8.starts(with: old.arguments.utf8),
                      call.arguments.utf8.dropFirst(old.arguments.utf8.count).allSatisfy({ [9, 10, 13, 32].contains($0) })
                else { throw AgentError.invalidResponse }
            }
            candidate[index] = call
        }
        if snapshot {
            // A terminal snapshot can complete a partial delta or repeat a sealed
            // call. It cannot revise or omit a call we already received.
            for (index, old) in calls {
                guard let call = candidate[index], old.id.isEmpty || call.id == old.id,
                      call.name.hasPrefix(old.name), call.arguments.hasPrefix(old.arguments)
                else { throw AgentError.invalidResponse }
            }
        }
        let ids = candidate.values.map(\.id).filter { !$0.isEmpty }
        // Only the last call may be a report. Nothing can follow the end of a run.
        let last = candidate.keys.max()
        guard Set(ids).count == ids.count,
              !candidate.contains(where: { $0.key != last && $0.value.name == "done" })
        else { throw AgentError.invalidResponse }
        if let reason = choice.finish_reason {
            guard reason == "stop" || (reason == "tool_calls" && !candidate.isEmpty)
            else { throw AgentError.invalidResponse }
        }
        let terminal = snapshot || choice.finish_reason != nil
        if terminal {
            guard candidate.isEmpty ? choice.finish_reason == "stop" :
                Set(candidate.keys) == Set(0..<candidate.count) && ids.count == candidate.count
            else { throw AgentError.invalidResponse }
            // Run the actions, then ask for a report based on their results.
            if let last, last > 0, candidate[last]?.name == "done" { candidate[last] = nil }
        }
        let fragment = body?.content
        let retained = snapshot && fragment != nil ? 0 : text.utf8.count
        guard (fragment?.utf8.count ?? 0) <= Self.maximumTextBytes - retained else {
            throw AgentError.invalidResponse
        }
        calls = candidate
        finished = terminal
        if snapshot {
            if let fragment { text = fragment }
            return nil
        }
        text += fragment ?? ""
        return fragment
    }
}
