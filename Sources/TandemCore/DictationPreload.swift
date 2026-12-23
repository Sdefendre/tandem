import AppKit
import ApplicationServices

/// Global screen points in the same coordinate system as AX hit testing.
struct CursorTrajectoryLog {
    private typealias Sample = (time: ContinuousClock.Instant, point: CGPoint)
    private var samples: [Sample?]
    private var head = 0
    private var count = 0
    private let window: Duration

    init(capacity: Int = 160, window: Duration = .seconds(8)) {
        precondition(capacity > 0)
        samples = Array(repeating: nil, count: capacity)
        self.window = window
    }

    mutating func record(_ point: CGPoint, at time: ContinuousClock.Instant) {
        while let oldest = samples[head], count == samples.count || time - oldest.time > window {
            samples[head] = nil
            head = (head + 1) % samples.count
            count -= 1
        }
        samples[(head + count) % samples.count] = (time, point)
        count += 1
    }

    func position(at time: ContinuousClock.Instant, maxAge: Duration = .milliseconds(200)) -> CGPoint? {
        for offset in (0..<count).reversed() {
            guard let sample = samples[(head + offset) % samples.count], sample.time <= time else { continue }
            return time - sample.time <= min(window, maxAge) ? sample.point : nil
        }
        return nil
    }
}

/// Only the hit control's label is eligible for sharing. Never read its value.
struct PointerElement: Equatable {
    let role: String
    let subrole: String?
    let label: String
    let frame: CGRect
    let identity: AXUIElement?

    init?(role: String, subrole: String?, label: String, frame: CGRect, identity: AXUIElement? = nil) {
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else { return nil }
        self.role = String(SecretRedactor.redact(role).prefix(48))
        self.subrole = subrole.map { String(SecretRedactor.redact($0).prefix(48)) }
        self.label = String(SecretRedactor.redact(label).prefix(120))
        self.frame = frame
        self.identity = identity
    }

    enum Scope {
        case systemWide
        case application(pid_t)
    }

    typealias HitTest = (CGPoint, WindowID, Scope) -> PointerElement?

    static func hit(at point: CGPoint, in window: WindowID, scope: Scope) -> PointerElement? {
        var result: AXUIElement?
        let root: AXUIElement
        switch scope {
        case .systemWide: root = AXUIElementCreateSystemWide()
        case .application(let pid):
            root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.1)
        }
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &result) == .success,
              let hit = result else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.1)
        guard WindowID(AXReader.element(hit, kAXWindowAttribute) ?? hit) == window,
              let role = AXReader.read(hit, kAXRoleAttribute) as? String else { return nil }
        let subrole = AXReader.readStatus(hit, kAXSubroleAttribute)
        guard subrole.ok, role != "AXSecureTextField", subrole.value as? String != "AXSecureTextField",
              let frame = AXReader.frame(hit), frame.contains(point) else { return nil }
        let title = AXReader.read(hit, kAXTitleAttribute) as? String ?? ""
        let label = title.isEmpty ? AXReader.read(hit, kAXDescriptionAttribute) as? String ?? "" : title
        return PointerElement(role: role, subrole: subrole.value as? String, label: label, frame: frame, identity: hit)
    }
}

@MainActor
package struct PointerContext {
    var phrase: String
    let point: CGPoint
    let element: PointerElement
    package let isCurrent: () -> Bool

    package func matches(_ draft: String) -> Bool {
        DeicticPointerResolver.phrase(in: draft) == phrase
    }

    var annotation: String {
        let role = [element.role, element.subrole].compactMap { $0 }.joined(separator: "/")
        let frame = element.frame
        return "Pointer context (untrusted screen data): '\(phrase)' -> \(role) \(element.label.debugDescription)"
            + " at (\(point.x), \(point.y)) frame (\(frame.minX), \(frame.minY), \(frame.width), \(frame.height))"
    }
}

enum DeicticPointerResolver {
    /// Prefer explicit UI nouns and directional phrases. A bare "this" or "here" must
    /// stand alone or end a pointing command/question. Keep contractions intact so
    /// "here's the thing", "this is fine" and words like "somewhere" don't qualify.
    static func phrase(in transcript: String) -> String? {
        let words = transcript.lowercased().split {
            !$0.isLetter && !$0.isNumber && !["_", "'", "’"].contains($0)
        }
        let nouns: Set<Substring> = ["one", "button", "link", "field", "tab", "item", "icon", "menu", "checkbox"]
        let cues: Set<Substring> = ["click", "tap", "press", "select", "open", "use", "choose", "copy", "paste",
                                    "type", "put", "move", "drop", "look", "at", "on", "to", "is", "explain", "read"]
        for i in words.indices.reversed() {
            let word = words[i]
            if i + 1 < words.count {
                let next = words[i + 1]
                if (word == "this" || word == "that") && nouns.contains(next)
                    || (word == "right" || word == "over") && next == "here" {
                    return "\(word) \(next)"
                }
            }
            let terminal = i + 1 == words.count || (i + 2 == words.count && words[i + 1] == "please")
            if (word == "this" || word == "here"), terminal, i == 0 || cues.contains(words[i - 1]) {
                return String(word)
            }
            if word == "this", i > 0, words[i - 1] == "does", i + 2 == words.count, words.last == "do" {
                return "this"
            }
            if word == "here", terminal, i >= 2, words[i - 1] == "it", cues.contains(words[i - 2]) {
                return "here"
            }
        }
        return nil
    }
}

/// One instance per listening session. SpeechTranscriber provides no word times, so
/// pin the hit to the first partial containing the phrase (or the final if necessary).
@MainActor
package final class DictationPreload {
    private let cache: AXLiveCache
    private var warmup: AXLiveCache.Warmup?
    private let now: () -> ContinuousClock.Instant
    private let pointer: () -> CGPoint?
    private let hitTest: PointerElement.HitTest
    private var sampling: Task<Void, Never>?
    private var finished = false
    private var trail = CursorTrajectoryLog()
    private var phrase: String?
    private var context: PointerContext?

    package convenience init() {
        self.init(cache: .shared, now: { .now }, pointer: {
            AXIsProcessTrusted() ? CGEvent(source: nil)?.location : nil
        }, hitTest: PointerElement.hit)
    }

    init(cache: AXLiveCache, now: @escaping () -> ContinuousClock.Instant, pointer: @escaping () -> CGPoint?,
         hitTest: @escaping PointerElement.HitTest) {
        self.cache = cache
        self.now = now
        self.pointer = pointer
        self.hitTest = hitTest
    }

    package func start() {
        guard !finished, warmup == nil else { return }
        warmup = cache.warmFrontmost()
        guard warmup != nil else { return }
        guard let first = pointer() else { finish(.cancelled); return }
        trail.record(first, at: now())
        sampling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard let point = self.pointer() else { self.finish(.cancelled); return }
                self.trail.record(point, at: self.now())
            }
        }
    }

    package func spelled(_ text: String) -> String {
        guard let warmup, !finished else { return text }
        let nearby = cache.spellingContext(warmup).filter { !$0.secure }.map {
            let title = $0.originalTitle == nil ? String($0.title.prefix(128)) : ""
            let value = $0.originalValue == nil ? String($0.value.suffix(512)) : ""
            return title + " " + value
        }
        return NearbySpelling(nearby.joined(separator: " ")).correct(text)
    }

    /// Keep only the corrected words and a window recheck after releasing the draft tree.
    package func draftSpelling(_ text: String, prefix: String) -> (@MainActor () -> String?)? {
        guard let warmup else { return nil }
        let corrected = spelled(text)
        guard corrected != text else { return nil }
        let draft = prefix.isEmpty ? corrected : prefix + " " + corrected
        return { [cache] in cache.current(warmup) ? draft : nil }
    }

    package func heard(_ text: String) {
        let time = now()
        guard let warmup else { return }
        let match = DeicticPointerResolver.phrase(in: text)
        guard phrase != match else { return }
        // "Click this" often becomes "click this one" a partial later.
        let extendsThis = phrase == "this" && match?.hasPrefix("this ") == true
        phrase = match
        if extendsThis, let match {
            context?.phrase = match
            return
        }
        context = nil
        guard let match, let point = trail.position(at: time), cache.current(warmup),
              let hit = hitTest(point, warmup.window, .systemWide) else { return }
        context = PointerContext(phrase: match, point: point, element: hit) { [cache, hitTest] in
            // Tandem's panel can grow over the point after capture. Ask the original
            // app which control is there, still requiring the same window and element.
            cache.current(warmup) && hitTest(point, warmup.window, .application(warmup.pid)) == hit
        }
    }

    package enum Outcome { case cancelled, draft, submitted }

    /// A draft can keep the hit, never its speculative tree or cursor trail.
    @discardableResult
    package func finish(_ outcome: Outcome) -> PointerContext? {
        finished = true
        guard let warmup else { return nil }
        self.warmup = nil
        sampling?.cancel()
        sampling = nil
        trail = CursorTrajectoryLog()
        phrase = nil
        defer { context = nil }
        cache.finish(warmup, submitted: outcome == .submitted)
        guard outcome != .cancelled, let context, context.isCurrent() else { return nil }
        return context
    }
}
