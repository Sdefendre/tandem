import Foundation
import Testing
@testable import TandemCore

@MainActor
struct LabelApostropheTests {
    private func router(_ titles: [String]) -> LocalCommandRouter {
        let window = snapshot(titles.map { UIAttributes(role: "AXButton", title: $0) })
        return LocalCommandRouter(resolveApp: { _ in nil }, frontWindow: { window })
    }

    // AppKit's own buttons use a typographic apostrophe.
    @Test(arguments: ["'", "\u{2019}"], ["'", "\u{2019}"])
    func eitherApostropheMatchesTheControl(shown: String, said: String) async {
        let local = router(["Save", "Don\(shown)t Save", "Cancel"])
        #expect(await local.route("click Don\(said)t Save")?.action == .press("e3"))
        #expect(await local.route("Press the don\(said)t save button.")?.action == .press("e3"))
    }

    @Test func controlsDifferingOnlyByApostropheNeedAChoice() async throws {
        let local = router(["Don\u{2019}t Allow", "Don't Allow"])
        #expect(await local.route("click don't allow") == nil)
        var offered = [String]()
        let route = try await local.route("click don't allow", settings: Settings()) { choices in
            offered = choices.map(\.label)
            return choices.first?.id
        }
        #expect(offered == ["Don\u{2019}t Allow", "Don't Allow"])
        #expect(route?.action == .press("e2"))
    }
}
