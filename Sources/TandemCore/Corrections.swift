import Foundation
import Observation

/// Keep failed dictation in arrival order with the corrections it interrupted.
/// Only queued items can reach the planner. A partial is always draft-only.
@MainActor @Observable
public final class Corrections {
    package struct Item: Identifiable {
        package let id = UUID()
        package let text: String
        fileprivate enum State { case queued, sending, draft }
        fileprivate var state: State
        fileprivate var pointer: PointerContext?
        fileprivate var local: String?
    }

    private var items: [Item] = []
    package var queued: [Item] { items.filter { $0.state == .queued } }
    public var pending: [String] { queued.map(\.text) }
    public var sending: [String] { items.filter { $0.state == .sending }.map(\.text) }

    public init() {}

    public func add(_ text: String) { add(text, pointer: nil) }

    package func add(_ text: String, pointer: PointerContext?, local: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        let clipped = Self.clip(text)
        items.append(Item(text: clipped, state: .queued, pointer: clipped == text ? pointer : nil,
                          local: local.map(Self.clip)))
    }

    /// Redact before the cut, so a key that crosses the limit can't leave an unrecognized fragment.
    package static func clip(_ text: String) -> String {
        text.count > 1_000 ? String(SecretRedactor.redact(text).prefix(1_000)) : text
    }

    package func savePartial(_ text: String) {
        items.append(Item(text: text, state: .draft))
    }

    public func discard(at index: Int, _ text: String) {
        let rows = queued
        guard rows.indices.contains(index), rows[index].text == text else { return }
        discard(id: rows[index].id)
    }

    package func discard(id: UUID) {
        items.removeAll { $0.id == id && $0.state == .queued }
    }

    package func cancelRun() {
        items.removeAll { $0.state != .draft }
    }

    /// Returns the follow-up draft, including corrections whose request never succeeded.
    @discardableResult
    public func drain() -> [String] {
        defer { items.removeAll() }
        return items.map(\.text)
    }

    @discardableResult
    func fold(into planner: Planner, loopback: Bool = false) -> PointerContext? {
        var pointer: PointerContext?
        for index in items.indices where items[index].state == .queued {
            let item = items[index]
            guard planner.correct(loopback ? item.local ?? item.text : item.text) else { break }
            // Only the latest correction can supply a target for this step.
            pointer = item.pointer
            items[index].state = .sending
            items[index].pointer = nil
            items[index].local = nil
        }
        return pointer
    }

    func applied(onEvent: Trail) {
        for text in sending { onEvent(.corrected(text)) }
        items.removeAll { $0.state == .sending }
    }
}
