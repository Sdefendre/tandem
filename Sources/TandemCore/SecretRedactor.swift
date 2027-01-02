import CoreGraphics
import Foundation

/// Masks well-known secret formats locally, before text or screenshots reach a model provider.
enum SecretRedactor {
    struct Match: Equatable {
        let range: NSRange
        let label: String
    }

    // Hex bytes of ASCII non-alphanumerics (00–2F, 3A–40, 5B–60, 7B–7F) for URL and JSON escapes.
    private static let nonAlnumHex = #"(?:[012][0-9A-Fa-f]|3[A-Fa-f]|40|5[B-Fb-f]|60|7[B-Fb-f])"#
    private static let nonAlnumUnicode = #"(?:00(?:"# + nonAlnumHex + #"|[89A-Fa-f][0-9A-Fa-f])|(?:0[1-9A-Fa-f]|[1-9A-Fa-f][0-9A-Fa-f])[0-9A-Fa-f]{2})"#
    // A token starts after anything but a letter or digit, after a JSON escape letter ("\n"),
    // or after a URL percent-escape ("%3D") or JSON unicode escape ("\u0022", "\u000A") for a
    // non-alphanumeric character. So "KEY_sk-…", "…\nsk-…", "%3Dsk-…" and "\u0022sk-…" match,
    // while "task-…", "ask-…", "t%61sk-…" and "t\u0061sk-…" do not.
    // Percent escapes for UTF-8 bytes (80–FF, as in "%C2%A0") count like their \u form.
    private static let nonAlnumByte = "(?:" + nonAlnumHex + "|[89A-Fa-f][0-9A-Fa-f])"
    private static let escapedStart = #"(?<=%"# + nonAlnumByte + #")|(?<=\\u"# + nonAlnumUnicode + ")"
    private static let start = #"(?:(?<![A-Za-z0-9])|(?<=\\[nrtbf])|"# + escapedStart + ")"
    private typealias Rule = (label: String, regex: NSRegularExpression)
    private static let key = #"PRIVATE KEY(?: BLOCK)?-----"#
    private static let privateKey: Rule = ("PRIVATE_KEY", try! NSRegularExpression(
        pattern: "-----BEGIN [A-Z0-9 ]*" + key + #"(?:[\s\S]*?-----END [A-Z0-9 ]*"# + key + #"|[\s\S]*)"#))
    // Consume proj- and ant- atomically. Counting the prefix as key material can make
    // the first half of a split key look complete.
    private static let apiKeyBody =
        #"(?:sk-(?:proj-|ant-)?+[A-Za-z0-9_-]{20,}|xai-[A-Za-z0-9]{20,}"#
            + #"|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{22,}|(?:AKIA|ASIA)[A-Z0-9]{16}"#
            + #"|AIza[0-9A-Za-z_-]{35}|(?:xox[abposre]|xapp)-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{20,}"#
            + #"|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{30,}|npm_[A-Za-z0-9]{36})"#
    private static let ssnBody = #"(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}"#
    private static let apiKey: Rule = ("API_KEY", try! NSRegularExpression(pattern: start + apiKeyBody))
    private static let ssn: Rule = ("SSN", try! NSRegularExpression(
        pattern: #"(?:(?<![\d-])|"# + escapedStart + ")" + ssnBody + #"(?![\d-])"#))
    private static let shortTokenCandidate = try! NSRegularExpression(pattern: apiKeyBody + "|" + ssnBody)
    private static let card: Rule = ("CARD", try! NSRegularExpression(
        pattern: #"(?<![0-9])[0-9](?:[ \-   ]?[0-9]){12,}+(?![0-9])"#))

    // A split JWT can cross fields until the signature. Stop at the end of the signature
    // field so a button such as "Save" cannot extend the match.
    private static func jwt(_ gap: String) -> Rule {
        let base64 = #"[A-Za-z0-9_-]"#
        let field = "(?:" + gap + base64 + ")"
        let dot = "(?:" + gap + "=){0,2}" + gap + #"\."#
        let header = start + "e" + gap + "y" + gap + "J" + field + "{5,}+"
        let body = dot + field + "{2,}+" + dot + "(?:" + gap + base64 + "+={0,2})?"
        // Consume a malformed header once. Retrying at every nested eyJ would scan
        // the same suffix repeatedly. Only matches with the body count below.
        return ("JWT", try! NSRegularExpression(pattern: header + "(" + body + ")?"))
    }
    private static let splitJWT = jwt(#"\n?"#)
    private static let rules = [privateKey, jwt(""), apiKey, ssn, card]

    private static func priority(_ label: String) -> Int { rules.firstIndex { $0.label == label } ?? rules.count }

    static func matches(in text: String) -> [Match] {
        merge(rules.flatMap { matches(in: text, using: $0) })
    }

    private static func matches(in text: String, using rule: Rule) -> [Match] {
        let range = NSRange(location: 0, length: text.utf16.count)
        return rule.regex.matches(in: text, range: range).flatMap { result -> [Match] in
            if rule.label == "JWT", result.range(at: 1).location == NSNotFound { return [] }
            let ranges = rule.label == "CARD" ? cards(in: text as NSString, run: result.range) : [result.range]
            return ranges.map { Match(range: $0, label: rule.label) }
        }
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
    /// The exemption never applies inside decoded tool-call arguments.
    static func redact(json value: Any, allowImageURL: Bool = true) -> Any {
        switch value {
        case let string as String: return redact(string)
        case let array as [Any]: return array.map { redact(json: $0, allowImageURL: allowImageURL) }
        case let object as [String: Any]:
            var result = [String: Any]()
            for (name, item) in object {
                if allowImageURL, name == "image_url", object["type"] as? String == "image_url",
                   let image = item as? [String: Any] {
                    result[name] = image.reduce(into: [String: Any]()) { part, entry in
                        let screenshot = entry.key == "url"
                            && (entry.value as? String)?.hasPrefix("data:image/jpeg;base64,") == true
                        part[entry.key] = screenshot ? entry.value : redact(json: entry.value, allowImageURL: false)
                    }
                } else if name == "arguments", let arguments = item as? String {
                    result[name] = redact(arguments: arguments)
                } else {
                    result[name] = redact(json: item, allowImageURL: allowImageURL)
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
              let data = try? JSONSerialization.data(withJSONObject: redact(json: decoded, allowImageURL: false),
                                                     options: .sortedKeys)
        else { return redact(arguments) }
        return String(decoding: data, as: UTF8.self)
    }

    // Card candidates within a digit run: a single 13–19 digit group, groups of four (the last may be
    // shorter, 13–19 digits in all), Amex 4-6-5 or Diners 4-6-4, with a card network prefix (3–6, or
    // Mastercard 2221–2720, which rules out runs of years) and Luhn-valid. Each start looks at no
    // more than five groups, so a long run of numbers is scanned in linear time.
    private static let separators: Set<unichar> = [0x20, 0x2D, 0xA0, 0x2009, 0x202F]
    private static let escape = try! NSRegularExpression(
        pattern: "(?:%" + nonAlnumByte + #"|\\u"# + nonAlnumUnicode + ")")

    /// How many leading digits of a run belong to an escape such as "%20" or "\u0022".
    private static func escapeDigits(in string: NSString, run: NSRange) -> Int {
        let from = max(0, run.location - 5), to = min(NSMaxRange(run), run.location + 4)
        guard from < run.location else { return 0 }
        let window = string.substring(with: NSRange(location: from, length: to - from))
        let offset = run.location - from
        for match in escape.matches(in: window, range: NSRange(location: 0, length: to - from)) {
            let end = NSMaxRange(match.range)
            if match.range.location < offset, end > offset { return end - offset }
        }
        return 0
    }

    private static func cards(in string: NSString, run: NSRange) -> [NSRange] {
        var groups = [NSRange]()
        var start = run.location
        for index in run.location...NSMaxRange(run) where index == NSMaxRange(run) || separators.contains(string.character(at: index)) {
            if index > start { groups.append(NSRange(location: start, length: index - start)) }
            start = index + 1
        }
        var ranges = cards(in: string, groups: groups)
        // "%204111…" is one run. Also read it without the escape's own digits.
        let skipped = escapeDigits(in: string, run: run)
        if skipped > 0, let head = groups.first, head.length > skipped {
            groups = Array(groups.prefix(5))
            groups[0] = NSRange(location: head.location + skipped, length: head.length - skipped)
            // The scan across sibling fields expects candidates in ascending order.
            ranges = (ranges + cards(in: string, groups: groups)).sorted { $0.location < $1.location }
        }
        return ranges
    }

    private static func cards(in string: NSString, groups: [NSRange]) -> [NSRange] {
        var ranges = [NSRange]()
        func accept(_ first: Int, _ last: Int) {
            let range = NSUnionRange(groups[first], groups[last])
            let digits = string.substring(with: range).filter(\.isNumber)
            if validCard(digits) { ranges.append(range) }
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

    private static func validCard(_ digits: String) -> Bool {
        let network = "3456".contains(digits.prefix(1)) || (2221...2720).contains(Int(digits.prefix(4)) ?? 0)
        return network && luhn(digits)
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

    /// One window in document order. Keep the UTF-16 ranges used by Foundation so a match can
    /// be mapped back to both the UI tree fields and their on-screen frames.
    /// `labels` holds the index of each title that precedes its own element's value.
    static func matches(in fragments: [String], parents: [Int], labels: Set<Int> = []) -> [[Match]] {
        var found = fragments.map { matches(in: $0) }
        let indices = fragments.indices.filter { !fragments[$0].isEmpty }
        guard indices.count > 1 else { return found }

        // A private key can span different parents, including a split BEGIN or END line.
        if fragments.contains(where: { $0.contains("-") }) {
            scan(indices, rule: privateKey)
        }
        for siblings in Dictionary(grouping: indices, by: { parents[$0] }).values where siblings.count > 1 {
            // A field's own label would otherwise separate its value from the value before it.
            // Both passes start from the same matches, so a label that happens to complete a
            // token cannot stop the second pass from finding the rest in the next value.
            let before = siblings.map { found[$0] }
            scanSiblings(siblings)
            guard !labels.isEmpty, siblings.contains(where: labels.contains) else { continue }
            let values = siblings.filter { !labels.contains($0) }
            guard values.count > 1 else { continue }
            let labeled = siblings.map { found[$0] }
            for (index, matches) in zip(siblings, before) { found[index] = matches }
            scanSiblings(values)
            for (index, (start, matches)) in zip(siblings, zip(before, labeled)) {
                found[index] += matches.dropFirst(start.count)
            }
        }
        return found.map(merge)

        func scanSiblings(_ siblings: [Int]) {
            scan(siblings, rule: card)
            scanNumericFields(siblings)
            if siblings.contains(where: { fragments[$0].contains(".") }) {
                scan(siblings, rule: splitJWT)
            }
            scanShortTokens(siblings)
        }

        // Separate controls may split a card at arbitrary positions. Inspect at most
        // five whole numeric fields, stopping at the first valid card before any counters.
        func scanNumericFields(_ siblings: [Int]) {
            for first in siblings.indices.dropLast() {
                var digits = ""
                for last in first..<min(first + 5, siblings.count) {
                    let field = fragments[siblings[last]]
                    guard !field.isEmpty, digits.utf8.count + field.utf8.count <= 19,
                          field.utf8.allSatisfy({ (48...57).contains($0) }) else { break }
                    digits += field
                    guard digits.utf8.count >= 13, validCard(digits) else { continue }
                    if last > first {
                        for index in siblings[first...last] {
                            let range = NSRange(location: 0, length: fragments[index].utf8.count)
                            found[index].append(Match(range: range, label: "CARD"))
                        }
                    }
                    break
                }
            }
        }

        func scan(_ indices: [Int], rule: Rule) {
            var text = ""
            var spans = [NSRange]()
            var offset = 0
            for index in indices {
                let fragment = fragments[index]
                if rule.label == "CARD", let last = text.utf16.last, let first = fragment.utf16.first,
                   !separators.contains(last), !separators.contains(first) {
                    text += " "
                    offset += 1
                } else if rule.label == "JWT", offset > 0 {
                    text += "\n"
                    offset += 1
                }
                let length = fragment.utf16.count
                spans.append(NSRange(location: offset, length: length))
                offset += length
                // Reserve LF as the JWT field boundary. Real line breaks still end a token.
                text += rule.label == "JWT" ? fragment.replacingOccurrences(of: "\n", with: " ", options: .literal) : fragment
            }
            var first = 0
            for match in matches(in: text, using: rule) {
                while NSMaxRange(spans[first]) <= match.range.location { first += 1 }
                let span = spans[first]
                guard NSMaxRange(match.range) > NSMaxRange(span) else { continue }
                // A card plus the count on the next control can also pass Luhn.
                if rule.label == "CARD", found[indices[first]].contains(where: {
                    $0.label == "CARD" && span.location + $0.range.location == match.range.location
                }) { continue }
                record(match, indices[first...], spans[first...])
            }
        }

        // Every key and SSN is recognizable within 40 characters (npm_ plus 36). Check
        // whole fields up to that point, stopping at the first complete token so a following
        // label cannot hide an SSN or become part of a key.
        func scanShortTokens(_ siblings: [Int]) {
            // SSNs contain a hyphen. Every API key rule needs a hyphen, an
            // underscore, or an uppercase A (AKIA, ASIA, AIza). Check the
            // whole group since even the prefix may span several fields.
            guard siblings.contains(where: { index in
                fragments[index].unicodeScalars.contains { $0 == "-" || $0 == "_" || $0 == "A" }
            }) else { return }
            // Most groups have no possible key or SSN. Check once without outer
            // boundaries: an adjacent label or digit must not hide a split token.
            // Only the field-aware scan below decides which fragments to mask.
            let joined = siblings.map { fragments[$0] }.joined()
            let range = NSRange(location: 0, length: joined.utf16.count)
            guard shortTokenCandidate.firstMatch(in: joined, range: range) != nil else { return }
            for first in siblings.indices.dropLast() {
                let index = siblings[first]
                let field = fragments[index]
                let length = field.utf16.count
                if found[index].contains(where: { NSMaxRange($0.range) == length }) { continue }
                var text = String(field.suffix(46)) // Includes context for a preceding Unicode escape.
                let tail = text.utf16.count
                var spans = [NSRange(location: 0, length: tail)]
                var offset = tail
                for next in siblings[(first + 1)...] {
                    let piece = fragments[next]
                    spans.append(NSRange(location: offset, length: piece.utf16.count))
                    offset += piece.utf16.count
                    text += piece
                    var complete = false
                    for rule in [apiKey, ssn] {
                        for match in matches(in: text, using: rule) where match.range.location < tail && NSMaxRange(match.range) > tail {
                            record(match, siblings[first...], spans[...], shift: length - tail)
                            complete = true
                        }
                    }
                    if complete || offset - tail >= 40 { break }
                }
            }
        }

        func record(_ match: Match, _ indices: ArraySlice<Int>, _ spans: ArraySlice<NSRange>, shift: Int = 0) {
            for (index, span) in zip(indices, spans) {
                if span.location >= NSMaxRange(match.range) { break }
                let part = NSIntersectionRange(match.range, span)
                let local = part.location - span.location + (span.location == 0 ? shift : 0)
                found[index].append(Match(range: NSRange(location: local, length: part.length), label: match.label))
            }
        }
    }

    // MARK: Screenshots

    /// On-screen text from Accessibility, in global top-left screen points. `frame` is `.null` when
    /// the element has no known position. `parent` IDs are scoped to `window`.
    struct TextBox: Sendable {
        var text: String
        var frame: CGRect
        var parent: Int
        var window = 0
        /// The title of an element whose value follows in the next box.
        var isLabel = false
    }

    /// Frames to cover, or nil when a box holding a secret has no known position.
    static func cover(_ boxes: [TextBox]) -> [CGRect]? {
        var covered = Array(repeating: false, count: boxes.count)
        for window in Dictionary(grouping: boxes.indices, by: { boxes[$0].window }).values {
            let labels = Set(window.indices.filter { boxes[window[$0]].isLabel })
            let found = matches(in: window.map { boxes[$0].text }, parents: window.map { boxes[$0].parent },
                                labels: labels)
            for (index, hits) in zip(window, found) where !hits.isEmpty { covered[index] = true }
        }
        let frames = boxes.indices.compactMap { covered[$0] ? boxes[$0].frame : nil }
        return frames.contains(where: \.isNull) ? nil : frames
    }

    /// Runs `cover` off the caller's actor (e.g. off `@MainActor` during screenshot preparation).
    nonisolated static func coverAsync(_ boxes: [TextBox]) async -> [CGRect]? {
        cover(boxes)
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
