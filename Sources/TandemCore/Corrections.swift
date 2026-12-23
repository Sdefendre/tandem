import Foundation
import Observation

/// Spoken corrections waiting for the running task's next step boundary.
/// The run loop hands them to the planner in arrival order just before it asks
/// for the next action. Stop discards them. Whatever is still queued when a run
/// ends is returned by `drain()` so the caller can offer it as a follow-up.
@MainActor @Observable
public final class Corrections {
    private var queued: [(text: String, pointer: PointerContext?, local: String?)] = []
    public var pending: [String] { queued.map(\.text) }
    /// Handed to the planner, but its request has not succeeded yet. Too late to discard.
    public private(set) var sending: [String] = []

    public init() {}

    public func add(_ text: String) { add(text, pointer: nil) }

    package func add(_ text: String, pointer: PointerContext?, local: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        let clipped = String(text.prefix(1_000))
        queued.append((clipped, clipped == text ? pointer : nil, local.map { String($0.prefix(1_000)) }))
    }

    /// Pulls back a queued correction before the run reaches it. The text guards
    /// against the queue having moved on since the user saw it.
    public func discard(at index: Int, _ text: String) {
        guard queued.indices.contains(index), queued[index].text == text else { return }
        queued.remove(at: index)
    }

    /// Empties the queue and returns the corrections that were never applied.
    @discardableResult
    public func drain() -> [String] {
        defer { sending.removeAll(); queued.removeAll() }
        return sending + pending
    }

    /// A planner that cannot revise its plan leaves the remaining corrections queued.
    @discardableResult
    func fold(into planner: Planner, loopback: Bool = false) -> PointerContext? {
        var pointer: PointerContext?
        while let item = queued.first, planner.correct(loopback ? item.local ?? item.text : item.text) {
            // Only the latest correction can supply a target for this step.
            pointer = item.pointer
            sending.append(queued.removeFirst().text)
        }
        return pointer
    }

    /// Called once the planner request carrying the folded corrections succeeded.
    func applied(onEvent: Trail) {
        for text in sending { onEvent(.corrected(text)) }
        sending.removeAll()
    }
}
