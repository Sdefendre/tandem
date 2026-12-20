import Foundation
import Testing
@testable import TandemCore

struct LiveSettingsTests {
    @Test func oldSettingsPreserveStillVisionAndToolRestrictions() throws {
        let old = """
        {"baseURL":"https://example.org/v1","model":"original","instructions":"rules",
         "maxSteps":5,"timeoutSeconds":30,"vision":true,"allowedTools":["screenshot"]}
        """
        var settings = try JSONDecoder().decode(Settings.self, from: Data(old.utf8))
        #expect(!settings.liveVision && !Settings().liveVision)
        #expect(settings.liveOptions.fps == 2 && settings.liveOptions.maxEdge == 768)
        #expect(settings.permits("screenshot") && !settings.permits("get_ui_tree"))
        #expect(try settings.provider().account == "https://example.org/v1")
        settings.liveVision = true
        settings.liveOptions.fps = 4
        let encoded = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: encoded) == settings)
    }

    @Test @MainActor func livePlannerRejectsRemoteProvidersBeforeFirstRequest() throws {
        var settings = Settings()
        settings.liveVision = true
        settings.vision = true
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            settings.baseURL = "http://\(host):18652/v1"
            _ = try ChatPlanner(goal: "read", settings: settings, apiKey: "")
        }
        settings.baseURL = "https://localhost.example.org/v1"
        #expect(throws: AgentError.remoteVision) {
            _ = try ChatPlanner(goal: "read", settings: settings, apiKey: "")
        }
    }

    @Test func liveVisionIsReadOnlyAndRequiresBothPermissions() throws {
        var settings = Settings()
        settings.liveVision = true
        #expect(throws: AgentError.invalidVision) { try settings.provider() }
        settings.vision = true
        let permitted = Tool.all.map(\.name).filter(settings.permits)
        #expect(Set(permitted) == ["list_apps", "get_ui_tree", "wait", "screenshot", "highlight",
                                   "annotate", "clear_annotations", "done"])
        for tool in ["get_ui_tree", "screenshot"] {
            settings.allowedTools = [tool]
            #expect(throws: AgentError.invalidVision) { try settings.provider() }
        }
        settings.allowedTools = ["get_ui_tree", "screenshot"]
        _ = try settings.provider()
        settings.liveOptions.fps = 0
        #expect(throws: AgentError.invalidVision) { try settings.provider() }
    }
}
