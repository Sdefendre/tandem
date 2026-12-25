import Foundation

/// A bounded vocabulary of masked AX words. Never use originalTitle or originalValue.
struct NearbySpelling {
    private static let common = Set("""
    a an and as at be by can click close copy delete do down edit file find for from go have he
    hello her here him home i id in is it link mail me my name new no not of on open or press read
    return right save search select send set she show stop text that the their then there this to
    type up use user was we what when where who will window with word would yes you your
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    // The system word list is local and requires no spell-check service.
    // Keep lowercase entries only, so proper names remain eligible for correction.
    private static let dictionary: Set<Substring>? = {
        guard let words = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return nil }
        return Set(words.split(separator: "\n").filter { $0.first?.isLowercase == true })
    }()

    private static func ordinary(_ word: String) -> Bool {
        guard word.allSatisfy(\.isLetter) else { return false }
        guard let dictionary else { return true }
        if dictionary.contains(word[...]) { return true }
        for suffix in ["s", "es", "ed", "ing", "ly"] where word.hasSuffix(suffix) {
            let stem = word.dropLast(suffix.count)
            if dictionary.contains(stem) || dictionary.contains((stem + "e")[...]) { return true }
        }
        for suffix in ["ies", "ied"] where word.hasSuffix(suffix) {
            if dictionary.contains((word.dropLast(suffix.count) + "y")[...]) { return true }
        }
        return false
    }

    private struct Candidate {
        let token: String
        let key: String
        let digits: [Substring]
        let compound: Bool

        init(_ token: String, digits: [Substring]? = nil) {
            self.token = token
            key = NearbySpelling.key(token)
            self.digits = digits ?? token.split { !$0.isNumber }
            compound = token.contains("_") || token.dropFirst().contains(where: \.isUppercase)
        }
    }

    private let tokens: Set<String>

    init(_ text: String) {
        let words = text.prefix(4096).split { !$0.isLetter && !$0.isNumber && !"_@.-+".contains($0) }
        tokens = Set(words.lazy.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".-+")) }
            .filter { word in
                (4...64).contains(word.count) && !Self.common.contains(word.lowercased())
                    && (word.contains("@") || word.contains("_") || word.contains(where: \.isUppercase))
                    && !word.contains("REDACTED")
            }.prefix(96))
    }

    private static func key(_ text: String) -> String {
        text.lowercased().filter { $0 != "_" && $0 != " " }
    }

    private static func near(_ a: String, _ b: String) -> Bool {
        guard a.first == b.first, abs(a.count - b.count) <= 1 else { return false }
        if a.count == b.count && zip(a,b).filter({ $0 != $1 }).count <= 1 { return true }
        let (long, short) = a.count > b.count ? (a,b) : (b,a)
        let prefix = zip(long, short).prefix { $0 == $1 }.count
        if long.dropFirst(prefix + 1) == short.dropFirst(prefix) { return true }
        func consonants(_ word: String) -> String { word.filter { !"aeiouy".contains($0) } }
        let sounds = consonants(a)
        return sounds.count >= 4 && sounds == consonants(b)
    }

    func correct(_ text: String) -> String {
        guard !tokens.isEmpty, text.count <= 2000 else { return text }
        let words = text.matches(of: /[\p{L}\p{N}_+.-]+@[\p{L}\p{N}.-]+\.\p{L}+|[\p{L}\p{N}_]+/)
        // For repeated lookups, index by the initial shared by exact and near matches.
        lazy var byInitial = Dictionary(grouping: tokens.map { Candidate($0) }, by: { $0.key.first })
        var result = "", start = text.startIndex
        for (index, word) in words.enumerated() where word.range.lowerBound >= start {
            for length in [3, 2, 1] where index + length <= words.count {
                let end = words[index + length - 1].range.upperBound
                let phrase = String(text[word.range.lowerBound..<end])
                guard phrase.count <= 64, phrase.filter({ $0 == " " }).count == length - 1,
                      length == 1 || phrase.allSatisfy({ $0.isLetter || $0 == " " }),
                      !phrase.lowercased().split(separator: " ").allSatisfy({ Self.common.contains(String($0)) })
                else { continue }
                let key = Self.key(phrase)
                guard key.count >= 4, length > 1 || !Self.ordinary(phrase.lowercased()) else { continue }
                // Preserve every numeric component, including leading zeroes and boundaries.
                let digits = phrase.split { !$0.isNumber }
                let eligible: [Candidate]
                if words.count == 1, !digits.isEmpty {
                    // A single word cannot reuse the index. Discard numeric mismatches first.
                    eligible = tokens.compactMap { token in
                        let components = token.split { !$0.isNumber }
                        return components == digits ? Candidate(token, digits: components) : nil
                    }
                } else {
                    guard let candidates = byInitial[key.first] else { continue }
                    eligible = candidates.filter { $0.digits == digits }
                }
                let exact = eligible.filter { $0.key == key }
                // An exact match to a plain Title-Case label prevents falling through to a
                // fuzzy compound identifier, while still staying unchanged itself.
                let hits = exact.isEmpty && key.count >= 6 ? eligible.filter { entry in
                    guard length == 1 || entry.compound else { return false }
                    let candidate = entry.key
                    if key.contains("@") || candidate.contains("@") {
                        guard key.contains("@"), key.split(separator: "@").last == candidate.split(separator: "@").last
                        else { return false }
                    }
                    return Self.near(key, candidate)
                } : exact
                guard hits.count == 1, let replacement = hits.first,
                      length == 1 || replacement.compound else { continue }
                result += text[start..<word.range.lowerBound] + replacement.token
                start = end
                break
            }
        }
        return result + text[start...]
    }
}
