import Foundation
import Testing
@testable import TandemCore

@MainActor
struct FastPlannerTests {
    private let routed = "deepseek/deepseek-v4.1-flash-1214"

    private func planner(_ base: String, _ model: String) throws -> ChatPlanner {
        var settings = Settings()
        settings.baseURL = base
        settings.model = model
        return try ChatPlanner(goal: "Which apps are open?", settings: settings, apiKey: "")
    }

    @Test func onlyTheSelectedProviderControlChangesThePayload() throws {
        let cases: [(String, String, String, [String: Any])] = [
            ("https://api.deepseek.com", "deepseek-flash", "thinking", ["type": "disabled"]),
            ("https://API.DEEPSEEK.COM/v1/", "deepseek-v4-pro", "thinking", ["type": "disabled"]),
            ("https://openrouter.ai/api/v1", routed, "reasoning", ["enabled": false]),
            ("https://OPENROUTER.AI/api/v1/", "deepseek/deepseek-v4-pro", "reasoning", ["enabled": false])
        ]
        for (base, model, field, value) in cases {
            let chat = try planner(base, model)
            var expected = try planner("https://example.org/v1", model).requestBody(liveImage: nil)
            expected[field] = value
            #expect(try ChatTransport.encode(chat.requestBody(liveImage: nil)) == ChatTransport.encode(expected))
            expected["stream"] = true
            #expect(try chat.body() == ChatTransport.encode(expected))
        }
    }

    @Test func otherEndpointsAndModelsKeepTheOriginalFields() throws {
        for (base, model) in [
            ("https://openrouter.ai/api/v1", "openai/gpt-5"),
            ("https://openrouter.ai/api/v1", "other/deepseek-flash"),
            ("https://openrouter.ai/api/v1", "deepseek-other/model"),
            ("https://api.openai.com/v1", "gpt-5"),
            ("https://api.openai.com/v1", "o3"),
            ("https://api.deepseek.com.example.org/v1", "deepseek-flash"),
            ("https://proxy.openrouter.ai/api/v1", routed),
            ("https://example.org/api.deepseek.com", routed),
            ("http://localhost:11434/v1", "deepseek-flash"),
            ("http://127.0.0.1:1234/v1", routed),
            ("http://127.0.0.1:18642/v1", routed),
            ("http://[::1]:8321/v1", routed)
        ] {
            let chat = try planner(base, model)
            let body = try chat.requestBody(liveImage: nil)
            #expect(Set(body.keys) == ["model", "messages", "tool_choice", "parallel_tool_calls", "tools"], "\(base) \(model)")
        }
    }
}
