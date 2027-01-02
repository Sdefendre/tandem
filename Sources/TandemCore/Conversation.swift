import Foundation

/// A small, provider-scoped record of completed requests. It deliberately contains
/// only the request and final report, which may include a disclosed change summary.
/// Raw UI trees, screenshots and tool calls stay within the task.
public struct ConversationTurn: Codable, Sendable, Equatable {
    public let request: String
    public let report: String

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(request: fields.decode(String.self, forKey: .request),
                      report: fields.decode(String.self, forKey: .report))
    }

    public init(request: String, report: String) {
        self.request = String(request.prefix(4_000))
        // Redact before any cut, so no later limit can leave part of a secret unrecognized.
        self.report = String(SecretRedactor.redact(report).prefix(4_000))
    }
}

/// Identifies a conversational boundary without ever incorporating an API key.
public struct ConversationScope: Hashable, Sendable {
    public let provider: String
    public let model: String
    private let allowedTools: Set<String>?
    private let vision: Bool
    private let liveVision: Bool

    public init?(settings: Settings) {
        guard let endpoint = ProviderEndpoint(settings.baseURL) else { return nil }
        provider = endpoint.account
        model = settings.model
        allowedTools = settings.allowedTools
        vision = settings.vision
        liveVision = settings.liveVision
    }
}

public enum ConversationContext {
    public static let maximumTurns = 8
    /// The bundled local Qwen profile has a 4,096-token context window. Keeping
    /// prior text below this ceiling leaves room for the system rules, a new goal,
    /// tools, and live observations.
    public static let maximumCharacters = 2_500

    /// Keeps newest complete turns and a bounded amount of text, so a long-running
    /// session cannot silently grow a provider request without limit. A long newest
    /// report is shortened, since dropping it would leave a follow-up with no context.
    public static func bounded(_ turns: [ConversationTurn]) -> [ConversationTurn] {
        var kept: [ConversationTurn] = []
        var remaining = maximumCharacters
        for var turn in turns.reversed() {
            if kept.isEmpty, turn.request.count < remaining, turn.request.count + turn.report.count > remaining {
                turn = ConversationTurn(request: turn.request,
                                        report: turn.report.prefix(remaining - turn.request.count - 1) + "…")
            }
            let size = turn.request.count + turn.report.count
            guard kept.count < maximumTurns, size <= remaining else { break }
            kept.append(turn)
            remaining -= size
        }
        return kept.reversed()
    }
}
