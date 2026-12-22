import Foundation
import Testing
@testable import TandemApp

@MainActor
struct SettingsFormTests {
    @Test func defaultProviderIsStillLocalQwen() {
        let settings = AgentSettings()
        #expect(settings.baseURL == "http://127.0.0.1:18642/v1")
        #expect(settings.model == "Qwen3-1.7B-Q4_K_M")
    }

    @Test(arguments: [
        (SettingsForm.LocalsModel.museGlimmer, "locals/muse-glimmer-1.5-30b-int4"),
        (.lfm3, "locals/lfm3-1.7b")
    ])
    func localsPresetOnlyEditsTheDraft(choice: SettingsForm.LocalsModel, id: String) throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let app = AppModel(defaults: defaults)
        let form = SettingsForm(model: app)
        form.draft.instructions = "Keep this edit."
        var expected = form.draft
        expected.baseURL = "http://127.0.0.1:8321/v1"
        expected.model = id

        form.applyLocalsPreset(choice)

        #expect(form.draft == expected)
        #expect(form.endpoint == expected.baseURL)
        #expect(form.canSave)
        #expect(app.settings == AgentSettings())
        form.revert()
        #expect(form.draft == AgentSettings())
    }
}
