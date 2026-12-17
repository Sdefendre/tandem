import CoreGraphics
import Foundation

/// Masks well-known secret formats locally, before text or screenshots reach a model provider.
enum SecretRedactor {
    struct Match: Equatable {
        let range: NSRange
        let label: String
    }

    // Earlier rules win when matches overlap.
    private static let rules: [(label: String, regex: NSRegularExpression)] = [
        ("PRIVATE_KEY", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----|[\s\S]*)"#),
        ("JWT", #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#),
        ("API_KEY", #"\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|xai-[A-Za-z0-9]{20,}"#
            + #"|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{22,}|(?:AKIA|ASIA)[A-Z0-9]{16}"#
            + #"|AIza[0-9A-Za-z_-]{35}|xox[abposr]-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{20,}"#
            + #"|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{30,}|npm_[A-Za-z0-9]{36})"#),
        ("SSN", #"(?<![\d-])(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}(?![\d-])"#),
        ("CARD", #"(?<!\d)\d(?:[ -]?\d){12,}(?!\d)"#)
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    static func matches(in text: String) -> [Match] {
        let string = text as NSString
        var found = [Match]()
        for rule in rules {
            for result in rule.regex.matches(in: text, range: NSRange(location: 0, length: string.length)) {
                let ranges = rule.label == "CARD" ? cards(in: string, run: result.range) : [result.range]
                for range in ranges where !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                    found.append(Match(range: range, label: rule.label))
                }
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    static func redact(_ text: String) -> String {
        let output = NSMutableString(string: text)
        for match in matches(in: text).reversed() {
            output.replaceCharacters(in: match.range, with: "[REDACTED_\(match.label)]")
        }
        return output as String
    }

    /// Redacts every string in a JSON-like value, except image data URLs Tandem builds itself.
    static func redact(json value: Any) -> Any {
        switch value {
        case let string as String: string.hasPrefix("data:image/jpeg;base64,") ? string : redact(string)
        case let array as [Any]: array.map { redact(json: $0) }
        case let object as [String: Any]: object.mapValues { redact(json: $0) }
        default: value
        }
    }

    // A digit run counts as a card only for 13–19 Luhn-valid digits that start and end at
    // separator boundaries, so a trailing expiry or a long numeric ID cannot hide or fake one.
    private static func cards(in string: NSString, run: NSRange) -> [NSRange] {
        var groups = [(range: NSRange, digits: String)]()
        var start = run.location
        for index in run.location...NSMaxRange(run) {
            let ended = index == NSMaxRange(run) || [" ", "-"].contains(string.substring(with: NSRange(location: index, length: 1)))
            if ended, index > start {
                let range = NSRange(location: start, length: index - start)
                groups.append((range, string.substring(with: range)))
            }
            if ended { start = index + 1 }
        }
        var ranges = [NSRange]()
        for first in groups.indices {
            var digits = ""
            for last in first..<groups.count {
                digits += groups[last].digits
                guard (13...19).contains(digits.count), luhn(digits) else { continue }
                // Merge overlapping candidates so no digit group of a card is left visible.
                let range = NSUnionRange(groups[first].range, groups[last].range)
                let merged = ranges.filter { NSIntersectionRange($0, range).length > 0 }.reduce(range, NSUnionRange)
                ranges = ranges.filter { NSIntersectionRange($0, range).length == 0 } + [merged]
            }
        }
        return ranges
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (offset, character) in digits.reversed().enumerated() {
            guard let digit = character.wholeNumberValue else { return false }
            sum += offset.isMultiple(of: 2) ? digit : (digit * 2 > 9 ? digit * 2 - 9 : digit * 2)
        }
        return sum.isMultiple(of: 10)
    }

    // MARK: Screenshots

    /// On-screen text from Accessibility, in global top-left screen points.
    struct TextBox {
        var text: String
        var frame: CGRect
        var parent: Int
    }

    /// Frames to cover: boxes holding a secret, plus every sibling a split secret spans.
    static func cover(_ boxes: [TextBox]) -> [CGRect] {
        var covered = Set(boxes.indices.filter { !matches(in: boxes[$0].text).isEmpty })
        for siblings in Dictionary(grouping: boxes.indices, by: { boxes[$0].parent }).values where siblings.count > 1 {
            var joined = ""
            var spans = [(index: Int, range: NSRange)]()
            for index in siblings {
                spans.append((index, NSRange(location: (joined as NSString).length, length: (boxes[index].text as NSString).length)))
                joined += boxes[index].text
            }
            for match in matches(in: joined) {
                covered.formUnion(spans.filter { NSIntersectionRange($0.range, match.range).length > 0 }.map(\.index))
            }
        }
        return covered.sorted().map { boxes[$0].frame }
    }

    /// Maps global points to image pixels for a capture of `display`, e.g. 2× on Retina.
    static func pixels(_ frames: [CGRect], display: CGRect, width: Int, height: Int) -> [CGRect] {
        let scaleX = CGFloat(width) / display.width, scaleY = CGFloat(height) / display.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        return frames.map {
            CGRect(x: ($0.minX - display.minX - 2) * scaleX, y: ($0.minY - display.minY - 2) * scaleY,
                   width: ($0.width + 4) * scaleX, height: ($0.height + 4) * scaleY).integral.intersection(bounds)
        }.filter { !$0.isEmpty }
    }

    /// Paints solid black over top-left pixel rectangles.
    static func blackout(_ image: CGImage, _ rects: [CGRect]) -> CGImage? {
        guard !rects.isEmpty else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let height = CGFloat(image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(rects.map { CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height) })
        return context.makeImage()
    }
}
