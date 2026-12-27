import Foundation

/// Decision 2 can select a phrase to try locally. It never supplies tool arguments.
@MainActor
struct DecisionRouter {
    var apiKey: String? = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]
    var send: @MainActor (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await transport.data(for: request, delegate: RefuseRedirects())
    }

    private static let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1
        config.timeoutIntervalForResource = 1
        return URLSession(configuration: config)
    }()

    private static let criteria: [String: String] = {
        var choices = [
            "open_app": "Open or focus a named application",
            "press": "Press a control with an explicit label",
            "none": "Anything else, including questions, negations, multiple actions or unclear requests"
        ]
        for phrase in LocalCommandRouter.chords.keys {
            choices[phrase.replacingOccurrences(of: " ", with: "_")] = phrase
        }
        for direction in ScrollDirection.allCases {
            choices["scroll_\(direction.rawValue)"] = "scroll \(direction.rawValue)"
            choices["scroll_\(direction.rawValue)_far"] = "scroll \(direction.rawValue) far"
        }
        return choices
    }()

    private struct Response: Decodable {
        struct Answer: Decodable {
            let choice: String
            let probabilities: [String: Double]
        }
        let answers: [String: Answer]
    }

    func phrase(for goal: String, settings: Settings) async -> String? {
        guard !Task.isCancelled, let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty, let text = LocalCommandRouter.singleRequest(goal) else { return nil }

        // Simple scroll commands already went through LocalCommandRouter. The
        // fixed choices here would discard an explicit pane or line count.
        if text.contains(/\b(?:scroll(?:s|ing|ed)?|page[ -]?(?:up|down))\b/) { return nil }
        if text.contains(/\b(?:lines?|rows?)\b/), text.contains(/\b(?:move|up|down|left|right)\b/) { return nil }

        // Shortcuts and generic motion can be paraphrased. The other two choices
        // require an explicit target, so skip the request if none could be used.
        lazy var launch: String? = {
            guard settings.permits("open_app"),
                  let match = text.wholeMatch(of: /(?:open|launch|start|focus|switch to|bring up|pull up|fire up) (?:the |my )?(.+?)(?: app)?/)
            else { return nil }
            return "open \(match.1)"
        }()
        lazy var press: String? = {
            guard settings.permits("press"),
                  let match = text.wholeMatch(of: /(?:tap|hit|press|click|select|choose) (?:on )?(?:the )?(.+?)(?: button)?/)
            else { return nil }
            return "press \(match.1)"
        }()
        guard settings.permits("key_combo") || settings.permits("scroll") || launch != nil || press != nil
        else { return nil }

        let question: [String: Any] = [
            "type": "choice",
            "instructions": "Select the single desktop command requested by the user. If unsure, choose none.",
            "criteria": Self.criteria
        ]
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
        var request = URLRequest(url: url, timeoutInterval: 1)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "model": "gemini-decision-2", "input": SecretRedactor.redact(goal), "questions": ["command": question]
        ]) else { return nil }
        request.httpBody = body
        guard let (data, response) = try? await send(request),
              !Task.isCancelled, let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let answer = try? JSONDecoder().decode(Response.self, from: data).answers["command"],
              let probability = answer.probabilities[answer.choice], (0.8...1).contains(probability)
        else { return nil }

        // Only use a target explicitly named in the request. Resolution stays in LocalCommandRouter.
        switch answer.choice {
        case "none": return nil
        case "open_app": return launch
        case "press": return press
        default: return Self.criteria[answer.choice]
        }
    }
}
