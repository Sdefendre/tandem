import CoreGraphics
import Foundation
import Testing
@testable import TandemCore

// Every secret below is fake: fixed filler assembled at runtime, never a real credential.
enum Fake {
    static let fill = String(repeating: "FAKE0", count: 8)
    static let openAI = "sk-" + "proj-" + fill
    static let anthropic = "sk-" + "ant-" + fill
    static let xai = "xai-" + fill
    static let github = "ghp" + "_" + fill
    static let githubPAT = "github" + "_pat_" + fill
    static let aws = "AKIA" + "FAKEFAKEFAKEFAKE"
    static let google = "AIza" + String(fill.prefix(35))
    static let slack = "xoxb" + "-000000000-" + fill
    static let jwt = "eyJ" + "hbGciOiJub25lIn0" + "." + "eyJzdWIiOiJmYWtlIn0" + "." + "ZmFrZXNpZ25hdHVyZQ"
    static let pem = "-----BEGIN RSA " + "PRIVATE KEY-----\nFAKEFAKEFAKE\nNOTAREALKEY\n-----END RSA " + "PRIVATE KEY-----"
    static let ssn = "123-" + "45-6789"
    static let card = luhn("411111111111111")         // 16 digits
    static let amex = luhn("37000000000000")          // 15 digits
    static var all: [String] { [openAI, anthropic, xai, github, githubPAT, aws, google, slack, jwt, pem, ssn, card, amex] }

    /// Appends the Luhn check digit.
    static func luhn(_ prefix: String) -> String {
        (0...9).map { prefix + String($0) }.first(where: SecretRedactor.luhn)!
    }
}

@Test func eachSecretTypeIsMasked() {
    let labels: [(String, String)] = [
        (Fake.openAI, "API_KEY"), (Fake.anthropic, "API_KEY"), (Fake.xai, "API_KEY"), (Fake.github, "API_KEY"),
        (Fake.githubPAT, "API_KEY"), (Fake.aws, "API_KEY"), (Fake.google, "API_KEY"), (Fake.slack, "API_KEY"),
        (Fake.jwt, "JWT"), (Fake.pem, "PRIVATE_KEY"), (Fake.ssn, "SSN"), (Fake.card, "CARD"), (Fake.amex, "CARD")
    ]
    for (secret, label) in labels {
        #expect(SecretRedactor.redact("key: \(secret) end") == "key: [REDACTED_\(label)] end", "\(label)")
    }
    let spaced = Fake.card.enumerated().map { $0.offset > 0 && $0.offset % 4 == 0 ? " \($0.element)" : "\($0.element)" }.joined()
    #expect(SecretRedactor.redact("card \(spaced) exp 12/29") == "card [REDACTED_CARD] exp 12/29")
    #expect(SecretRedactor.redact("card " + spaced.replacingOccurrences(of: " ", with: "-")) == "card [REDACTED_CARD]")
    // A trailing number in the same run cannot hide a card.
    #expect(SecretRedactor.redact(spaced + " 12") == "[REDACTED_CARD] 12")
}

@Test func pemBlockIsMaskedWholeEvenWhenTruncated() {
    let text = "before\n\(Fake.pem)\nafter"
    #expect(SecretRedactor.redact(text) == "before\n[REDACTED_PRIVATE_KEY]\nafter")
    let cut = "before\n" + Fake.pem.prefix(40)
    #expect(SecretRedactor.redact(cut) == "before\n[REDACTED_PRIVATE_KEY]")
}

@Test func ordinaryTextIsPreserved() {
    let luhnInvalid = String(Fake.card.dropLast()) + String((Fake.card.last!.wholeNumberValue! + 1) % 10)
    let text = """
    Meeting 2026-12-16 at 10:30. Call (555) 123-4567 or +1-555-123-4567. Order 1234567890.
    sketch skip sk-short task-list ask-me eyJ AKIA xoxb ghp_ short. Total 1,234,567.89.
    Invalid card \(luhnInvalid). Tracking 1Z999AA10123456784. Zip 94105-1234. ID 000-12-3456.
    """
    #expect(SecretRedactor.redact(text) == text)
}

@Test @MainActor func requestBodyCarriesNoSecrets() throws {
    var settings = Settings()
    settings.vision = true
    settings.instructions = "Use " + Fake.xai
    let planner = try ChatPlanner(goal: "Paste \(Fake.openAI) into the form", settings: settings, apiKey: "")
    let call = #"{"type":"function","id":"1","function":{"name":"screenshot","arguments":"{}"}}"#
    _ = try planner.consume(Data(#"{"choices":[{"message":{"role":"assistant","tool_calls":[\#(call)]}}]}"#.utf8))
    let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
    planner.observe(ActionResult(Fake.all.joined(separator: "\n"), image: image))
    let body = String(decoding: try planner.body(), as: UTF8.self)
    for secret in Fake.all + [Fake.pem.replacingOccurrences(of: "\n", with: "\\n")] {
        #expect(!body.contains(secret))
        // JSONSerialization may escape "/" and similar; the base64 filler must not survive either.
        #expect(!body.contains(String(secret.suffix(12)).replacingOccurrences(of: "\n", with: "\\n")))
    }
    #expect(body.contains("[REDACTED_API_KEY]") && body.contains("[REDACTED_CARD]") && body.contains("[REDACTED_PRIVATE_KEY]"))
    // The image part is kept intact; its pixels were redacted before encoding.
    #expect(body.contains(("data:image/jpeg;base64," + image.base64EncodedString()).replacingOccurrences(of: "/", with: "\\/")))
}

@Test func uiTreeMasksSecretsBeforeTruncating() {
    let tree = UITree(root: 0, attributes: { _ in
        UIAttributes(role: "AXStaticText", value: String(repeating: "x", count: 230) + Fake.card)
    }, children: { _ in [] })
    #expect(!tree.text.contains(String(Fake.card.prefix(10))))
}

@Test func coverFindsSecretsSplitAcrossSiblings() {
    let half = Fake.openAI.count / 2
    let boxes = [
        SecretRedactor.TextBox(text: "Name", frame: CGRect(x: 0, y: 0, width: 10, height: 10), parent: 1),
        SecretRedactor.TextBox(text: String(Fake.openAI.prefix(half)), frame: CGRect(x: 10, y: 0, width: 10, height: 10), parent: 2),
        SecretRedactor.TextBox(text: String(Fake.openAI.dropFirst(half)), frame: CGRect(x: 20, y: 0, width: 10, height: 10), parent: 2),
        SecretRedactor.TextBox(text: "SSN \(Fake.ssn)", frame: CGRect(x: 0, y: 20, width: 10, height: 10), parent: 3),
        SecretRedactor.TextBox(text: "Plain", frame: CGRect(x: 0, y: 40, width: 10, height: 10), parent: 3)
    ]
    #expect(SecretRedactor.cover(boxes) == [boxes[1].frame, boxes[2].frame, boxes[3].frame])
}

@Test func screenshotRedactionPaintsOnlyTheSecretPixels() throws {
    // A 2x Retina capture of a display whose global frame starts at (100, 50) points.
    let display = CGRect(x: 100, y: 50, width: 60, height: 40)
    let (width, height) = (120, 80)
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let original = try #require(context.makeImage())
    // Secret text at global points (120, 60) size 10x5 maps to pixels (36, 16)-(64, 38) with 2 pt padding.
    let rects = try #require(SecretRedactor.pixels([CGRect(x: 120, y: 60, width: 10, height: 5)],
                                                    display: display, width: width, height: height))
    #expect(rects == [CGRect(x: 36, y: 16, width: 28, height: 18)])
    let redacted = try #require(SecretRedactor.blackout(original, rects))
    let pixels = try #require(redacted.dataProvider?.data as Data?)
    func isBlack(_ x: Int, _ y: Int) -> Bool { // top-left pixel coordinates
        let offset = y * redacted.bytesPerRow + x * 4
        return pixels[offset] == 0 && pixels[offset + 1] == 0 && pixels[offset + 2] == 0
    }
    for y in 0..<height {
        for x in 0..<width {
            #expect(isBlack(x, y) == rects[0].contains(CGPoint(x: x, y: y)), "pixel \(x),\(y)")
        }
    }
}

// MARK: Review follow-ups. All secrets are fake.

private func box(_ text: String, x: CGFloat = 0, parent: Int, window: Int = 0) -> SecretRedactor.TextBox {
    SecretRedactor.TextBox(text: text, frame: CGRect(x: x, y: CGFloat(window) * 100, width: 10, height: 10),
                           parent: parent, window: window)
}

private func grouped(_ digits: String, _ sizes: [Int], _ separator: String = " ") -> String {
    var rest = Substring(digits), parts = [String]()
    for size in sizes { parts.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
    return parts.joined(separator: separator)
}

@Test func longNumericOutputIsScannedQuickly() {
    for separator in [" ", "-"] {
        let text = (0..<10_000).map { String($0 % 10) }.joined(separator: separator)
        let started = Date()
        _ = SecretRedactor.redact(text)
        #expect(Date().timeIntervalSince(started) < 1, "separator \(separator.debugDescription)")
    }
    let groups = (0..<2_500).map { _ in "1234" }.joined(separator: " ")
    let started = Date()
    _ = SecretRedactor.redact(groups)
    #expect(Date().timeIntervalSince(started) < 1)
}

@Test func cardsNeedPlausibleShapes() {
    let years = "2023 2024 2025 2026"
    let grid = "1 2 3 4 5 6 7\n8 9 10 11 12 13 14\n15 16 17 18 19 20 21\n22 23 24 25 26 27 28\n29 30 31"
    let row = (1...31).map(String.init).joined(separator: " ")
    for text in [years, grid, row, "0000 0000 0000 0000", "0000000000000000", "1 2 3 4 5 6 7 8 9 1 2 3 4 5 6"] {
        #expect(SecretRedactor.redact(text) == text, "\(text)")
    }
    let diners = Fake.luhn("3056930902590")                  // 14 digits
    let visa13 = Fake.luhn("422222222222")                   // 13 digits
    let visa19 = Fake.luhn("411111111111111111")             // 19 digits
    for card in [grouped(Fake.amex, [4, 6, 5]), grouped(diners, [4, 6, 4]), grouped(visa13, [4, 4, 4, 1]),
                 grouped(visa19, [4, 4, 4, 4, 3]), visa19, grouped(Fake.card, [4, 4, 4, 4], "\u{00A0}"),
                 grouped(Fake.card, [4, 4, 4, 4], "\u{2009}"), grouped(Fake.card, [4, 4, 4, 4], "\u{202F}")] {
        #expect(SecretRedactor.redact("pay \(card) now") == "pay [REDACTED_CARD] now", "\(card)")
    }
    // A Luhn-valid number in an implausible grouping is left alone.
    let odd = grouped(Fake.card, [3, 5, 4, 4])
    #expect(SecretRedactor.redact(odd) == odd)
}

@Test func overlappingSecretsAreMaskedTogether() {
    let text = "\(Fake.ssn) 4111 1111 1111 1111 end"
    let redacted = SecretRedactor.redact(text)
    #expect(!redacted.contains("6789") && !redacted.contains("1111") && redacted.hasSuffix(" end"), "\(redacted)")
    let glued = SecretRedactor.redact("x \(Fake.openAI)-\(Fake.card) y")
    #expect(!glued.contains("FAKE0") && !glued.contains(String(Fake.card.suffix(6))), "\(glued)")
}

@Test @MainActor func onlyTheScreenshotPartIsExempt() throws {
    var settings = Settings()
    settings.vision = true
    settings.instructions = "data:image/jpeg;base64," + Fake.github
    let planner = try ChatPlanner(goal: "data:image/jpeg;base64,\(Fake.openAI)", settings: settings, apiKey: "")
    let call = #"{"type":"function","id":"1","function":{"name":"screenshot","arguments":"{}"}}"#
    _ = try planner.consume(Data(#"{"choices":[{"message":{"role":"assistant","tool_calls":[\#(call)]}}]}"#.utf8))
    planner.observe(ActionResult("data:image/jpeg;base64," + Fake.xai, image: Data([0xFF, 0xD8])))
    let body = String(decoding: try planner.body(), as: UTF8.self)
    for secret in [Fake.openAI, Fake.github, Fake.xai] { #expect(!body.contains(secret)) }
    let url = "data:image/jpeg;base64," + Data([0xFF, 0xD8]).base64EncodedString()
    #expect(body.contains(#""url":""# + url.replacingOccurrences(of: "/", with: "\\/") + #"""#))
    // Any other string in an image part, or a non-JPEG data URL, is still redacted.
    let part = SecretRedactor.redact(json: ["type": "image_url", "image_url": ["url": "https://x.test/?k=" + Fake.xai,
                                                                               "detail": Fake.openAI]]) as? [String: Any]
    let image = part?["image_url"] as? [String: String]
    #expect(image?["url"] == "https://x.test/?k=[REDACTED_API_KEY]" && image?["detail"] == "[REDACTED_API_KEY]")
}

@Test func tokensAfterEscapesAndUnderscoresAreFound() {
    for prefix in [#"{"out":"a\n"#, #"line\t"#, "KEY_", "export TOKEN=", #"\\n"#] {
        for secret in [Fake.openAI, Fake.jwt, Fake.github, Fake.aws] {
            #expect(!SecretRedactor.redact(prefix + secret + #"\n"}"#).contains(secret), "\(prefix) \(secret.prefix(4))")
        }
    }
    // Still never inside a word.
    let words = "task-" + Fake.fill + " ask-" + Fake.fill + " flask-" + Fake.fill + " heyJ" + "abcdefgh.abcdefgh.abcdefgh"
    #expect(SecretRedactor.redact(words) == words)
}

@Test func toolCallArgumentsAreRedactedAsJSON() throws {
    let arguments = try JSONSerialization.data(withJSONObject: [
        "script": "echo " + Fake.pem.prefix(40), "note": "after", "key": "KEY_" + Fake.openAI
    ])
    let messages: [[String: Any]] = [["role": "assistant", "tool_calls": [[
        "type": "function", "id": "1",
        "function": ["name": "run_applescript", "arguments": String(decoding: arguments, as: UTF8.self)]
    ]]]]
    let redacted = try #require(SecretRedactor.redact(json: messages) as? [[String: Any]])
    let calls = try #require(redacted[0]["tool_calls"] as? [[String: Any]])
    let text = try #require((calls[0]["function"] as? [String: Any])?["arguments"] as? String)
    let decoded = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String])
    #expect(decoded == ["script": "echo [REDACTED_PRIVATE_KEY]", "note": "after", "key": "KEY_[REDACTED_API_KEY]"])
}

@Test func coverHandlesLabelsWindowsAndKeyLines() {
    // (a) A label sibling before a split key does not hide the key's start.
    let half = Fake.xai.count / 2
    let labelled = [box("Token", parent: 1), box(String(Fake.xai.prefix(half)), x: 10, parent: 1),
                    box(String(Fake.xai.dropFirst(half)), x: 20, parent: 1)]
    #expect(SecretRedactor.cover(labelled) == [labelled[1].frame, labelled[2].frame])
    // (b) Parent IDs restart in every window, so equal IDs in two windows are not siblings.
    let windows = [box(String(Fake.xai.prefix(half)), parent: 1, window: 0),
                   box(String(Fake.xai.dropFirst(half)), parent: 1, window: 1)]
    #expect(SecretRedactor.cover(windows) == [])
    // (d) A key shown one line per element, under different parents, is covered from BEGIN to END.
    let pem = Fake.pem.components(separatedBy: "\n")
    let lines = [box("Notes", parent: 1)] + pem.enumerated().map { box($0.element, x: 10, parent: 10 + $0.offset) }
        + [box("After", parent: 99)]
    #expect(SecretRedactor.cover(lines) == pem.indices.map { lines[$0 + 1].frame })
    // Without an END line, everything after the header is covered.
    let cut = [box(pem[0], parent: 1), box(pem[1], parent: 2), box("more", parent: 3)]
    #expect(SecretRedactor.cover(cut)?.count == 3)
    // A secret without a known position makes the whole screenshot fail closed.
    #expect(SecretRedactor.cover([SecretRedactor.TextBox(text: Fake.ssn, frame: .null, parent: 1)]) == nil)
    #expect(SecretRedactor.cover([SecretRedactor.TextBox(text: "plain", frame: .null, parent: 1)]) == [])
}

@Test func splitCardsNeedCardShapedPieces() {
    let pieces = grouped(Fake.card, [4, 4, 4, 4]).components(separatedBy: " ")
    let fields = pieces.enumerated().map { box($0.element, x: CGFloat($0.offset) * 10, parent: 1) }
    #expect(SecretRedactor.cover(fields)?.count == 4)
    // Calendar cells glued together are not a card.
    let days = (1...31).map { box(String($0), x: CGFloat($0) * 10, parent: 1) }
    #expect(SecretRedactor.cover(days) == [])
}

@Test func uiTreeMasksSecretsSplitAcrossElements() {
    struct Node { var info: UIAttributes; var children = [Node]() }
    let half = Fake.openAI.count / 2
    let pem = Fake.pem.components(separatedBy: "\n")
    let root = Node(info: UIAttributes(role: "AXWindow", title: "Form"), children: [
        Node(info: UIAttributes(role: "AXGroup"), children: [
            Node(info: UIAttributes(role: "AXStaticText", value: "Key")),
            Node(info: UIAttributes(role: "AXStaticText", value: String(Fake.openAI.prefix(half)))),
            Node(info: UIAttributes(role: "AXStaticText", value: String(Fake.openAI.dropFirst(half))))
        ]),
        Node(info: UIAttributes(role: "AXTextField", title: String(Fake.xai.prefix(10)), value: String(Fake.xai.dropFirst(10)))),
        Node(info: UIAttributes(role: "AXGroup"), children: pem.map {
            Node(info: UIAttributes(role: "AXGroup"), children: [Node(info: UIAttributes(role: "AXStaticText", value: $0))])
        })
    ])
    let tree = UITree(root: root, attributes: \.info, children: \.children)
    for secret in [Fake.openAI, Fake.xai] {
        #expect(!tree.text.contains(String(secret.prefix(half))) && !tree.text.contains(String(secret.suffix(half))))
    }
    for line in pem.dropFirst() { #expect(!tree.text.contains(line), "\(line)") }
    #expect(tree.text.contains(#""Key""#) && tree.text.contains(#""Form""#))
    // Window, three texts, the field and one text per key line; groups without text are pruned.
    #expect(tree.lines.count == 5 + pem.count)
}

@Test func extraFormatsAreMasked() {
    let pgp = "-----BEGIN PGP " + "PRIVATE KEY BLOCK-----\n\nFAKEFAKE\n-----END PGP " + "PRIVATE KEY BLOCK-----"
    let shortJWT = "eyJ" + "hbGciOiJub25lIn0" + "." + "e30" + "."
    let padded = "eyJ" + "hbGciOiJub25lIn0=" + "." + "eyJzdWIiOiJmYWtlIn0=" + "." + "c2ln"
    let cases: [(String, String)] = [
        (pgp, "PRIVATE_KEY"), ("xoxe" + "-1-" + Fake.fill, "API_KEY"), ("xapp" + "-1-A0-" + Fake.fill, "API_KEY"),
        (shortJWT, "JWT"), (padded, "JWT")
    ]
    for (secret, label) in cases {
        #expect(SecretRedactor.redact("a \(secret) b") == "a [REDACTED_\(label)] b", "\(label)")
    }
}

@Test @MainActor func secretModelNameIsRefused() throws {
    var settings = Settings()
    settings.model = Fake.openAI
    let planner = try ChatPlanner(goal: "hi", settings: settings, apiKey: "")
    #expect(throws: AgentError.secretInModel) { try planner.body() }
}

@Test func pixelsRefuseEmptyGeometry() {
    let frames = [CGRect(x: 0, y: 0, width: 10, height: 10)]
    #expect(SecretRedactor.pixels(frames, display: .zero, width: 100, height: 100) == nil)
    #expect(SecretRedactor.pixels(frames, display: CGRect(x: 0, y: 0, width: 10, height: 10), width: 0, height: 100) == nil)
}

@Test func mastercardTwoSeriesIsStillACard() {
    let card = Fake.luhn("222100000000000")
    #expect(SecretRedactor.redact(grouped(card, [4, 4, 4, 4])) == "[REDACTED_CARD]")
    let years = "2019 2020 2021 2022 2023 2024 2025 2026 2027 2028 2029 2030"
    #expect(SecretRedactor.redact(years) == years)
}

/// Runs the AppleScript helper from this package's build products.
private func runHelper(_ script: String) throws -> String {
    let build = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../.build").standardized
    let helper = try #require(["debug", "out/Products/Debug"].map { build.appending(path: $0 + "/TandemScript") }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) })
    let process = Process()
    process.executableURL = helper
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
    try input.fileHandleForWriting.close()
    let data = try output.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

@Test func scriptHelperNeverCutsASecretInHalf() throws {
    // 8,180 bytes of text, then a fake key that crosses the helper's 8,192-byte limit.
    let lines = #"set s to """# + "\nrepeat 409 times\nset s to s & \"0123456789012345678\" & linefeed\nend repeat\n"
    let keyed = try runHelper(lines + "return s & \"\(Fake.xai)\"")
    #expect(keyed.hasSuffix("\n[output truncated]") && !keyed.contains("xai-") && keyed.utf8.count <= 8192 + 19)
    // One long line: the cut backs up to a space and drops a trailing partial card number.
    let words = #"set s to """# + "\nrepeat 818 times\nset s to s & \"word word \"\nend repeat\n"
    let carded = try runHelper(words + "return s & \"pay \(grouped(Fake.card, [4, 4, 4, 4]))\"")
    #expect(carded.hasSuffix("word pay\n[output truncated]") || carded.hasSuffix("word\n[output truncated]"), "\(carded.suffix(40))")
    #expect(try runHelper("return \"short\"") == "short")
}
