import Foundation
import Testing
@testable import TandemCore

@MainActor
struct ReplannedInspectionTests {
    private func prepare(_ goal: String, executor: MacExecutor, corrections: Corrections) async throws -> any Planner {
        let local = LocalCommandRouter(resolveApp: { _ in nil }, frontWindow: { nil })
        return try await Agent.prepare(goal: goal, settings: Settings(), providerKey: { "" }, context: [],
            executor: executor, highlight: { _, _ in }, onEvent: { _ in }, local: local,
            decision: DecisionRouter(apiKey: nil), corrections: corrections).0
    }

    // Only the live desktop adopts a local snapshot, so an inspection stands in for its retained IDs.
    @Test func chatPlannerCannotUseIDsLeftByASupersededLocalCommand() async throws {
        let desktop = FormDesktop()
        let executor = MacExecutor(desktop: desktop)
        _ = try await executor.execute(.getUITree)
        #expect(executor.context(for: .press("e3")).hasSuffix("AXButton OK "))

        let corrections = Corrections()
        corrections.add("Actually, point at the other button")
        let planner = try await prepare("click OK", executor: executor, corrections: corrections)
        #expect(planner is ChatPlanner)

        #expect(executor.context(for: .press("e3")).hasSuffix("unknown control"))
        for action: Action in [.highlight("e3"), .press("e3"), .setValue(id: "e2", value: "Ada")] {
            _ = executor.context(for: action)
            let result = try await executor.execute(action)
            #expect(result.failed && result.text == "Element changed. Inspect the UI again.", "\(action.name)")
        }
        #expect(desktop.dispatched.isEmpty)

        // A fresh inspection approved for this planner works as usual.
        _ = executor.context(for: .getUITree)
        #expect(try await !executor.execute(.getUITree).failed)
        _ = executor.context(for: .highlight("e3"))
        #expect(try await !executor.execute(.highlight("e3")).failed)
        #expect(desktop.dispatched == [.highlight("e3")])
    }

    @Test func localCommandsKeepTheirRetainedIDs() async throws {
        let executor = MacExecutor(desktop: FormDesktop())
        _ = try await executor.execute(.getUITree)
        let planner = try await prepare("scroll down", executor: executor, corrections: Corrections())
        #expect(planner is LocalFastPathPlanner)
        #expect(executor.context(for: .press("e3")).hasSuffix("AXButton OK "))
    }
}
