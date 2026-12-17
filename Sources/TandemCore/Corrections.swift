import Foundation
import Observation

/// Spoken corrections waiting for the running task's next step boundary.
/// The run loop hands them to the planner in arrival order just before it asks
/// for the next action. Stop discards them. Whatever is still queued when a run
/// ends is returned by `drain()` so the caller can offer it as a follow-up.
@MainActor @Observable
public final class Corrections {
    public private(set) var pending: [String] = []

    public init() {}

    public func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        pending.append(String(text.prefix(1_000)))
    }

    /// Empties the queue and returns the corrections that were never applied.
    @discardableResult
    public func drain() -> [String] {
        defer { pending.removeAll() }
        return pending
    }

    /// A planner that cannot revise its plan leaves the remaining corrections queued.
    func fold(into planner: Planner, onEvent: Trail) {
        while let text = pending.first, planner.correct(text) {
            pending.removeFirst()
            onEvent(.corrected(text))
        }
    }
}
