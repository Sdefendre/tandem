import CoreGraphics
import Foundation

/// Masks well-known secret formats locally, before text or screenshots reach a model provider.
enum SecretRedactor {
    struct Match: Equatable {
        let range: NSRange
        let label: String
    }

    // A token starts after anything but a letter or digit, or right after the letter of an escape such
    // as "\n" in serialized JSON. So "KEY_sk-…" and "…\nsk-…" match, but "task-…" or "ask-…" do not.
    private static let start = #"(?:(?<![A-Za-z0-9])|(?<=\\[nrtbf]))"#
    private static let key = #"PRIVATE KEY(?: BLOCK)?-----"#
    private static let pemBegin = try! NSRegularExpression(pattern: "-----BEGIN [A-Z0-9 ]*" + key)
    private static let pemEnd = try! NSRegularExpression(pattern: "-----END [A-Z0-9 ]*" + key)

    // Listed by priority: when matches overlap they are merged and the earlier label is shown.
    private static let rules: [(label: String, regex: NSRegularExpression)] = [
        ("PRIVATE_KEY", "-----BEGIN [A-Z0-9 ]*" + key + #"(?:[\s\S]*?-----END [A-Z0-9 ]*"# + key + #"|[\s\S]*)"#),
        ("JWT", start + #"eyJ[A-Za-z0-9_-]{5,}={0,2}\.[A-Za-z0-9_-]{2,}={0,2}\.(?:[A-Za-z0-9_-]+={0,2})?"#),
        ("API_KEY", start + #"(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|xai-[A-Za-z0-9]{20,}"#
            + #"|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{22,}|(?:AKIA|ASIA)[A-Z0-9]{16}"#
            + #"|AIza[0-9A-Za-z_-]{35}|(?:xox[abposre]|xapp)-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{20,}"#
            + #"|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{30,}|npm_[A-Za-z0-9]{36})"#),
        ("SSN", #"(?<![\d-])(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}(?![\d-])"#),
        // Digit runs with single separators: space, dash, no-break, thin or narrow no-break space.
        ("CARD", #"(?<![0-9])[0-9](?:[ \-   ]?[0-9]){12,}+(?![0-9])"#)
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    private static func priority(_ label: String) -> Int { rules.firstIndex { $0.label == label } ?? rules.count }

    static func matches(in text: String) -> [Match] {
        let string = text as NSString
        var found = [Match]()
        for rule in rules {
            for result in rule.regex.matches(in: text, range: NSRange(location: 0, length: string.length)) {
                let ranges = rule.label == "CARD" ? cards(in: string, run: result.range) : [result.range]
                found += ranges.map { Match(range: $0, label: rule.label) }
            }
        }
        return merge(found)
    }

    /// Unions overlapping matches, so no part of any overlapping secret stays visible.
    private static func merge(_ found: [Match]) -> [Match] {
        var merged = [Match]()
        for match in found.sorted(by: { $0.range.location < $1.range.location }) {
            if let last = merged.last, NSIntersectionRange(last.range, match.range).length > 0 {
                let label = priority(match.label) < priority(last.label) ? match.label : last.label
                merged[merged.count - 1] = Match(range: NSUnionRange(last.range, match.range), label: label)
            } else {
                merged.append(match)
            }
        }
        return merged
    }

    static func redact(_ text: String) -> String { mask(text, matches(in: text)) }

    /// Replaces sorted, non-overlapping matches with their labels.
    static func mask(_ text: String, _ matches: [Match]) -> String {
        let output = NSMutableString(string: text)
        for match in matches.reversed() {
            output.replaceCharacters(in: match.range, with: "[REDACTED_\(match.label)]")
        }
        return output as String
    }

    /// Redacts every string in a JSON-like message list. Only the URL of an `image_url` part that
    /// holds a JPEG data URL (the screenshot Tandem built and already redacted) is left as is.
    static func redact(json value: Any) -> Any {
        switch value {
        case let string as String: return redact(string)
        case let array as [Any]: return array.map { redact(json: $0) }
        case let object as [String: Any]:
            var result = [String: Any]()
            for (name, item) in object {
                if name == "image_url", object["type"] as? String == "image_url", let image = item as? [String: Any] {
                    result[name] = image.reduce(into: [String: Any]()) { part, entry in
                        let screenshot = entry.key == "url"
                            && (entry.value as? String)?.hasPrefix("data:image/jpeg;base64,") == true
                        part[entry.key] = screenshot ? entry.value : redact(json: entry.value)
                    }
                } else if name == "arguments", let arguments = item as? String {
                    result[name] = redact(arguments: arguments)
                } else {
                    result[name] = redact(json: item)
                }
            }
            return result
        default: return value
        }
    }

    // Tool-call arguments are serialized JSON: redact the decoded values and re-encode them, so a
    // truncated PEM block cannot swallow the closing quotes and braces.
    private static func redact(arguments: String) -> String {
        guard let decoded = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)),
              decoded is [String: Any] || decoded is [Any],
              let data = try? JSONSerialization.data(withJSONObject: redact(json: decoded), options: .sortedKeys)
        else { return redact(arguments) }
        return String(decoding: data, as: UTF8.self)
    }

    // Card candidates within a digit run: a single 13–19 digit group, groups of four (the last may be
    // shorter, 13–19 digits in all), Amex 4-6-5 or Diners 4-6-4, with a card network prefix (3–6, or
    // Mastercard 2221–2720, which rules out runs of years) and Luhn-valid. Each start looks at no
    // more than five groups, so a long run of numbers is scanned in linear time.
    private static let separators: Set<unichar> = [0x20, 0x2D, 0xA0, 0x2009, 0x202F]

    private static func cards(in string: NSString, run: NSRange) -> [NSRange] {
        var groups = [NSRange]()
        var start = run.location
        for index in run.location...NSMaxRange(run) where index == NSMaxRange(run) || separators.contains(string.character(at: index)) {
            if index > start { groups.append(NSRange(location: start, length: index - start)) }
            start = index + 1
        }
        var ranges = [NSRange]()
        func accept(_ first: Int, _ last: Int) {
            let range = NSUnionRange(groups[first], groups[last])
            let digits = string.substring(with: range).filter(\.isNumber)
            let network = "3456".contains(digits.prefix(1)) || (2221...2720).contains(Int(digits.prefix(4)) ?? 0)
            if network, luhn(digits) { ranges.append(range) }
        }
        for first in groups.indices {
            let lengths = groups[first...].prefix(5).map(\.length)
            if (13...19).contains(lengths[0]) { accept(first, first) }
            if lengths.count >= 3, lengths[0] == 4, lengths[1] == 6, (4...5).contains(lengths[2]) { accept(first, first + 2) }
            var digits = 0
            for (offset, length) in lengths.enumerated() {
                guard length <= 4 else { break }
                digits += length
                if digits > 19 { break }
                if digits >= 13 { accept(first, first + offset) }
                if length != 4 { break }
            }
        }
        return ranges
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        var nonzero = false
        for (offset, character) in digits.reversed().enumerated() {
            guard let digit = character.wholeNumberValue else { return false }
            nonzero = nonzero || digit != 0
            sum += offset.isMultiple(of: 2) ? digit : (digit * 2 > 9 ? digit * 2 - 9 : digit * 2)
        }
        return nonzero && sum.isMultiple(of: 10)
    }

    // MARK: Split text

    /// Secrets in text fragments read from one window in document order, per fragment. Besides each
    /// fragment alone, it finds secrets split across fragments that share a parent (styled runs, or
    /// an element's title and value), and every line of a private key split across elements.
    static func matches(in fragments: [String], parents: [Int]) -> [[Match]] {
        var found = fragments.map { matches(in: $0) }
        for siblings in Dictionary(grouping: fragments.indices, by: { parents[$0] }).values where siblings.count > 1 {
            let ordered = siblings.sorted()
            for first in ordered.indices {
                // Joined from each sibling on, so a label before it cannot hide a token start. Cards are
                // matched with a space at each boundary, so only card-shaped groups count.
                for (separator, cards) in [("", false), (" ", true)] {
                    for (index, range) in split(ordered[first...].map { fragments[$0] }, separator, cards: cards) {
                        found[ordered[first + index]].append(range)
                    }
                }
            }
        }
        var open = false
        for index in fragments.indices {
            let text = fragments[index]
            let length = (text as NSString).length
            var cursor = 0
            while true {
                let rest = NSRange(location: cursor, length: length - cursor)
                if open {
                    guard let end = pemEnd.firstMatch(in: text, range: rest) else {
                        if rest.length > 0 { found[index].append(Match(range: rest, label: "PRIVATE_KEY")) }
                        break
                    }
                    found[index].append(Match(range: NSRange(location: cursor, length: NSMaxRange(end.range) - cursor),
                                              label: "PRIVATE_KEY"))
                    cursor = NSMaxRange(end.range)
                    open = false
                } else {
                    guard let begin = pemBegin.firstMatch(in: text, range: rest) else { break }
                    cursor = NSMaxRange(begin.range)
                    open = true
                }
            }
        }
        return found.map(merge)
    }

    /// Matches in the joined fragments that span more than one of them, as (fragment, local range).
    private static func split(_ fragments: [String], _ separator: String, cards: Bool) -> [(Int, Match)] {
        guard fragments.count > 1 else { return [] }
        // A split secret is short: look at the first fragment's tail and up to 1024 characters after it.
        var joined = String(fragments[0].suffix(1024))
        var spans = [NSRange(location: 0, length: (joined as NSString).length)]
        var budget = 1024
        for fragment in fragments.dropFirst() where budget > 0 {
            let piece = String(fragment.prefix(budget))
            joined += separator
            spans.append(NSRange(location: (joined as NSString).length, length: (piece as NSString).length))
            joined += piece
            budget -= piece.count
        }
        var result = [(Int, Match)]()
        for match in matches(in: joined) where (match.label == "CARD") == cards {
            let touched = spans.indices.filter { NSIntersectionRange(spans[$0], match.range).length > 0 }
            guard touched.count > 1 else { continue }
            for index in touched {
                let local = NSIntersectionRange(spans[index], match.range)
                // The first fragment was cut to its tail; shift back to its own coordinates.
                let shift = index == 0 ? (fragments[0] as NSString).length - spans[0].length : -spans[index].location
                result.append((index, Match(range: NSRange(location: local.location + shift, length: local.length),
                                            label: match.label)))
            }
        }
        return result
    }

    // MARK: Screenshots

    /// On-screen text from Accessibility, in global top-left screen points. `frame` is `.null` when
    /// the element has no known position. `parent` IDs are scoped to `window`.
    struct TextBox {
        var text: String
        var frame: CGRect
        var parent: Int
        var window = 0
    }

    /// Frames to cover, or nil when a box holding a secret has no known position.
    static func cover(_ boxes: [TextBox]) -> [CGRect]? {
        var covered = [Int]()
        for window in Dictionary(grouping: boxes.indices, by: { boxes[$0].window }).values {
            let ordered = window.sorted()
            let found = matches(in: ordered.map { boxes[$0].text }, parents: ordered.map { boxes[$0].parent })
            covered += zip(ordered, found).filter { !$0.1.isEmpty }.map(\.0)
        }
        let frames = covered.sorted().map { boxes[$0].frame }
        return frames.contains(where: \.isNull) ? nil : frames
    }

    /// Maps global points to image pixels for a capture of `display`, e.g. 2× on Retina.
    /// Nil for an empty display or image, so the caller refuses the capture.
    static func pixels(_ frames: [CGRect], display: CGRect, width: Int, height: Int) -> [CGRect]? {
        guard display.width > 0, display.height > 0, width > 0, height > 0 else { return nil }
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
