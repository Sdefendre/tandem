import Foundation

/// Global Accessibility points, measured from the top left of the primary display.
public enum Annotation: Equatable, Sendable {
    case circle(CGRect, text: String? = nil)
    case arrow(from: CGPoint, to: CGPoint, text: String? = nil)
    case label(at: CGPoint, text: String)

    static let coordinateLimit = 100_000
    static let sizeLimit = 8_192
    static let textLimit = 64

    static func validate(_ point: CGPoint) throws {
        let limit = CGFloat(coordinateLimit)
        guard abs(point.x) <= limit, abs(point.y) <= limit else {
            throw Tool.InvalidValue("Use finite global screen points between -\(coordinateLimit) and \(coordinateLimit).")
        }
    }

    static func validate(_ text: String) throws {
        guard (1...textLimit).contains(text.unicodeScalars.count),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw Tool.InvalidValue("Use 1 to \(textLimit) characters of plain text on one line.")
        }
    }

    func validate() throws {
        switch self {
        case .circle(let rect, let text):
            try Self.validate(rect.origin)
            try Self.validate(CGPoint(x: rect.maxX, y: rect.maxY))
            let range = 1...CGFloat(Self.sizeLimit)
            guard range.contains(rect.size.width), range.contains(rect.size.height) else {
                throw Tool.InvalidValue("Circle width and height must be 1 to \(Self.sizeLimit) points.")
            }
            if let text { try Self.validate(text) }
        case .arrow(let start, let end, let text):
            try Self.validate(start)
            try Self.validate(end)
            guard start != end else { throw Tool.InvalidValue("Use distinct arrow endpoints.") }
            if let text { try Self.validate(text) }
        case .label(let point, let text):
            try Self.validate(point)
            try Self.validate(text)
        }
    }
}

/// Element references are resolved once, against the last approved inspection, before storing any marks.
public enum AnnotationRequest: Equatable, Sendable {
    case positioned(Annotation)
    case circle(id: String, text: String? = nil)
    case arrow(id: String, from: CGPoint? = nil, text: String? = nil)
    case label(id: String, text: String)

    func resolve(in displays: [AnnotationDisplay] = [], frame: (String) throws -> CGRect) throws -> Annotation {
        switch self {
        case .positioned(let mark): return mark
        case .circle(let id, let text): return .circle(try frame(id), text: text)
        case .arrow(let id, let from, let text):
            let rect = try frame(id)
            let end = CGPoint(x: rect.midX, y: rect.midY)
            if let from { return .arrow(from: from, to: end, text: text) }
            var start = CGPoint(x: rect.minX - 64, y: rect.minY - 48)
            if let screen = displays.first(where: { $0.axFrame.contains(end) })?.axFrame {
                if start.x < screen.minX { start.x = min(screen.maxX - 8, rect.maxX + 64) }
                if start.y < screen.minY { start.y = min(screen.maxY - 8, rect.maxY + 48) }
            }
            return .arrow(from: start, to: end, text: text)
        case .label(let id, let text):
            let rect = try frame(id)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            var anchor = CGPoint(x: center.x, y: rect.maxY + 32)
            if let screen = displays.first(where: { $0.axFrame.contains(center) })?.axFrame,
               anchor.y + 24 > screen.maxY {
                anchor.y = max(screen.minY + 24, rect.minY - 32)
            }
            return .label(at: anchor, text: text)
        }
    }
}

struct AnnotationStore {
    static let limit = 12
    private(set) var marks = [Annotation]()

    mutating func add(_ batch: [Annotation], replace: Bool = false) throws {
        guard !batch.isEmpty, batch.count <= Self.limit - (replace ? 0 : marks.count) else {
            throw Tool.InvalidValue("Keep 1 to \(Self.limit) marks. Replace or clear existing annotations first.")
        }
        for mark in batch { try mark.validate() }
        marks = replace ? batch : marks + batch
    }

    mutating func clear() { marks.removeAll() }
}

/// AppKit screen frames are bottom-left based. A Canvas is top-left based, in points
/// regardless of backing scale. Draw the original shape and clip at each display seam.
struct AnnotationDisplay {
    let frame: CGRect
    let primaryMaxY: CGFloat

    var axFrame: CGRect {
        CGRect(x: frame.minX, y: primaryMaxY - frame.maxY, width: frame.width, height: frame.height)
    }

    func local(_ point: CGPoint) -> CGPoint {
        let globalY = primaryMaxY - point.y
        return CGPoint(x: point.x - frame.minX, y: frame.maxY - globalY)
    }

    func local(_ rect: CGRect) -> CGRect {
        CGRect(origin: local(rect.origin), size: rect.size)
    }

    func shows(_ mark: Annotation) -> Bool {
        switch mark {
        case .circle(let rect, _): axFrame.intersects(rect)
        case .arrow(_, let point, _), .label(let point, _): axFrame.contains(point)
        }
    }
}
