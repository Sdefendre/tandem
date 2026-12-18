import Foundation
import Observation

/// Spoken corrections waiting for the running task's next step boundary.
/// The run loop hands them to the planner in arrival order just before it asks
/// for the next action. Stop discards them. Whatever is still queued when a run
/// ends is returned by `drain()` so the caller can offer it as a follow-up.
@MainActor @Observable
public final class Corrections {
    public private(set) var pending: [String] = []
    /// Handed to the planner, but its request has not succeeded yet. Too late to discard.
    public private(set) var sending: [String] = []

    public init() {}

    public func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        pending.append(String(text.prefix(1_000)))
    }

    /// Pulls back a queued correction before the run reaches it. The text guards
    /// against the queue having moved on since the user saw it.
    public func discard(at index: Int, _ text: String) {
        guard pending.indices.contains(index), pending[index] == text else { return }
        pending.remove(at: index)
    }

    /// Empties the queue and returns the corrections that were never applied.
    @discardableResult
    public func drain() -> [String] {
        defer { sending.removeAll(); pending.removeAll() }
        return sending + pending
    }

    /// A planner that cannot revise its plan leaves the remaining corrections queued.
    func fold(into planner: Planner) {
        while let text = pending.first, planner.correct(text) {
            sending.append(pending.removeFirst())
        }
    }

    /// Called once the planner request carrying the folded corrections succeeded.
    func applied(onEvent: Trail) {
        for text in sending { onEvent(.corrected(text)) }
        sending.removeAll()
    }
}
