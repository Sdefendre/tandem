import Foundation

/// Caption colors in sRGB. Omitted colors keep their default styling.
public struct AnnotationColors: Equatable, Sendable {
    let text: UInt32?
    let background: UInt32?

    public init() {
        text = nil
        background = nil
    }

    public init(text: String?, background: String?) throws {
        self.text = try text.map(Self.rgb)
        self.background = try background.map(Self.rgb)
    }

    private static func rgb(_ hex: String) throws -> UInt32 {
        let digits = hex.dropFirst()
        guard hex.first == "#", digits.utf8.count == 3 || digits.utf8.count == 6,
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let rgb = UInt32(digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits), radix: 16)
        else { throw Tool.InvalidValue("Use #RGB or #RRGGBB for caption colors.") }
        return rgb
    }
}

/// Global Accessibility points, measured from the top left of the primary display.
public enum Annotation: Equatable, Sendable {
    case circle(CGRect, text: String? = nil, colors: AnnotationColors = .init())
    case arrow(from: CGPoint, to: CGPoint, text: String? = nil, colors: AnnotationColors = .init())
    case label(at: CGPoint, text: String, colors: AnnotationColors = .init())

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
        case .circle(let rect, let text, _):
            try Self.validate(rect.origin)
            try Self.validate(CGPoint(x: rect.maxX, y: rect.maxY))
            let range = 1...CGFloat(Self.sizeLimit)
            guard range.contains(rect.size.width), range.contains(rect.size.height) else {
                throw Tool.InvalidValue("Circle width and height must be 1 to \(Self.sizeLimit) points.")
            }
            if let text { try Self.validate(text) }
        case .arrow(let start, let end, let text, _):
            try Self.validate(start)
            try Self.validate(end)
            guard start != end else { throw Tool.InvalidValue("Use distinct arrow endpoints.") }
            if let text { try Self.validate(text) }
        case .label(let point, let text, _):
            try Self.validate(point)
            try Self.validate(text)
        }
    }
}

/// Element references are resolved once, against the last approved inspection, before storing any marks.
public enum AnnotationRequest: Equatable, Sendable {
    case positioned(Annotation)
    case circle(id: String, text: String? = nil, colors: AnnotationColors = .init())
    case arrow(id: String, from: CGPoint? = nil, text: String? = nil, colors: AnnotationColors = .init())
    case label(id: String, text: String, colors: AnnotationColors = .init())

    func resolve(in displays: [AnnotationDisplay] = [], frame: (String) throws -> CGRect) throws -> Annotation {
        switch self {
        case .positioned(let mark): return mark
        case .circle(let id, let text, let colors): return .circle(try frame(id), text: text, colors: colors)
        case .arrow(let id, let from, let text, let colors):
            let rect = try frame(id)
            let end = CGPoint(x: rect.midX, y: rect.midY)
            if let from { return .arrow(from: from, to: end, text: text, colors: colors) }
            var start = CGPoint(x: rect.minX - 64, y: rect.minY - 48)
            if let screen = displays.first(where: { $0.axFrame.contains(end) })?.axFrame {
                if start.x < screen.minX { start.x = min(screen.maxX - 8, rect.maxX + 64) }
                if start.y < screen.minY { start.y = min(screen.maxY - 8, rect.maxY + 48) }
            }
            return .arrow(from: start, to: end, text: text, colors: colors)
        case .label(let id, let text, let colors):
            let rect = try frame(id)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            var anchor = CGPoint(x: center.x, y: rect.maxY + 32)
            if let screen = displays.first(where: { $0.axFrame.contains(center) })?.axFrame,
               anchor.y + 24 > screen.maxY {
                anchor.y = max(screen.minY + 24, rect.minY - 32)
            }
            return .label(at: anchor, text: text, colors: colors)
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
        case .circle(let rect, _, _): axFrame.intersects(rect)
        case .arrow(_, let point, _, _), .label(let point, _, _): axFrame.contains(point)
        }
    }
}
