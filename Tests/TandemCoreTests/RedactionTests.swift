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
    static let card = "411111111111111" + "1"
    static let amex = "37000000000000" + "2"
    static var all: [String] { [openAI, anthropic, xai, github, githubPAT, aws, google, slack, jwt, pem, ssn, card, amex] }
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
    let luhnInvalid = "411111111111111" + "2"
    let text = """
    Meeting 2026-12-16 at 10:30. Call (555) 123-4567 or +1-555-123-4567. Order 1234567890.
    sketch skip sk-short task-list ask-me eyJ AKIA xoxb ghp_ short. Total 1,234,567.89.
    Invalid card \(luhnInvalid). Tracking 1Z999AA10123456784. Zip 94105-1234. ID 000-12-3456.
    """
    #expect(SecretRedactor.redact(text) == text)
}

private func screenshotURLs(in body: Data) throws -> [String] {
    let request = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    return try screenshotURLs(in: request)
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
    let data = try planner.body()
    let body = String(decoding: data, as: UTF8.self)
    for secret in Fake.all + [Fake.pem.replacingOccurrences(of: "\n", with: "\\n")] {
        #expect(!body.contains(secret))
        // JSONSerialization may escape "/" and similar; the base64 filler must not survive either.
        #expect(!body.contains(String(secret.suffix(12)).replacingOccurrences(of: "\n", with: "\\n")))
    }
    #expect(body.contains("[REDACTED_API_KEY]") && body.contains("[REDACTED_CARD]") && body.contains("[REDACTED_PRIVATE_KEY]"))
    // The image part is kept intact; its pixels were redacted before encoding.
    #expect(try screenshotURLs(in: data) == ["data:image/jpeg;base64," + image.base64EncodedString()])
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
    let diners = "3056930902590" + "4"
    let visa13 = "422222222222" + "2"
    let visa19 = "411111111111111111" + "0"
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
    let data = try planner.body()
    let body = String(decoding: data, as: UTF8.self)
    for secret in [Fake.openAI, Fake.github, Fake.xai] { #expect(!body.contains(secret)) }
    let url = "data:image/jpeg;base64," + Data([0xFF, 0xD8]).base64EncodedString()
    #expect(try screenshotURLs(in: data) == [url])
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
    let card = "222100000000000" + "9"
    #expect(SecretRedactor.redact(grouped(card, [4, 4, 4, 4])) == "[REDACTED_CARD]")
    let years = "2019 2020 2021 2022 2023 2024 2025 2026 2027 2028 2029 2030"
    #expect(SecretRedactor.redact(years) == years)
}

/// Runs the AppleScript helper from this package's build products.
private func runHelper(_ script: String) throws -> String {
    final class TestBundle {}
    let products = [Bundle(for: TestBundle.self).bundleURL, Bundle.main.executableURL]
    let helpers = products.compactMap { $0?.deletingLastPathComponent().appending(path: "TandemScript") }
    let helper = try #require(helpers.first { FileManager.default.isExecutableFile(atPath: $0.path) })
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
    try #require(process.terminationStatus == 0)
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

// MARK: Accessibility fragments and output boundaries

@Test func splitCardsPreserveExistingSeparators() {
    let groups = grouped(Fake.card, [4, 4, 4, 4]).components(separatedBy: " ")
    for sep in ["-", " ", "\u{00A0}", "\u{2009}", "\u{202F}"] {
        let trailing = groups.enumerated().map {
            box($0.offset < 3 ? $0.element + sep : $0.element, x: CGFloat($0.offset) * 10, parent: 1)
        }
        #expect(SecretRedactor.cover(trailing)?.count == 4, "trailing \(sep.debugDescription)")
        let leading = groups.enumerated().map {
            box($0.offset > 0 ? sep + $0.element : $0.element, x: CGFloat($0.offset) * 10, parent: 1)
        }
        #expect(SecretRedactor.cover(leading)?.count == 4, "leading \(sep.debugDescription)")
    }
    // Doubled separators and non-card shapes still fail card-shape checks.
    let doubled = [box(groups[0] + "-", parent: 1), box("-" + groups[1] + "-", x: 10, parent: 1),
                   box(groups[2] + "-", x: 20, parent: 1), box(groups[3], x: 30, parent: 1)]
    #expect(SecretRedactor.cover(doubled) == [])
    let days = (1...31).map { box("\($0)-", x: CGFloat($0) * 10, parent: 1) }
    #expect(SecretRedactor.cover(days) == [])
}

private struct ScreenNode {
    var info: UIAttributes
    var frame: CGRect?
    var readable = true
    var children = [ScreenNode]()
    var complete = true

    func scan(budget: Int = 1000, depth: Int = 20) -> AXReader.ScreenText {
        AXReader.collectTextBoxes(root: self, window: 7, budgetLimit: budget, depthLimit: depth,
                                  attributes: { ($0.info, $0.readable) }, frame: \.frame,
                                  children: { node, _ in (node.children, node.complete) })
    }
}

@Test func screenshotTextBoxesSplitTitleAndValue() {
    let target = CGRect(x: 10, y: 20, width: 200, height: 24)
    let field = UIAttributes(role: "AXTextField", title: String(Fake.xai.prefix(10)), value: String(Fake.xai.dropFirst(10)))
    let root = ScreenNode(info: UIAttributes(role: "AXWindow", title: "Settings"), frame: nil, children: [
        ScreenNode(info: field, frame: target),
        ScreenNode(info: UIAttributes(role: "AXStaticText", value: "Plain"), frame: nil)
    ])
    let screen = root.scan()
    #expect(!screen.refused && screen.fallbackFrames.isEmpty)
    #expect(screen.boxes.filter { $0.frame == target && $0.window == 7 }.map(\.text) == [field.title, field.value])
    #expect(SecretRedactor.cover(screen.boxes) == [target, target])
}

@Test func secureFieldsAreBlackedOutEvenThoughTheirTextIsNeverRead() {
    let secret = CGRect(x: 10, y: 20, width: 200, height: 24)
    let button = CGRect(x: 10, y: 60, width: 80, height: 24)
    // A secure field reports its role and bounds but withholds its value, so there is no
    // recognized secret to black out. The control itself still has to be covered.
    let secure = UIAttributes(role: "AXTextField", secure: true)
    let root = ScreenNode(info: UIAttributes(role: "AXWindow", title: "Sign In"), frame: nil, children: [
        ScreenNode(info: secure, frame: secret),
        ScreenNode(info: UIAttributes(role: "AXButton", title: "Sign In"), frame: button)
    ])
    let screen = root.scan()
    #expect(!screen.refused)
    #expect(screen.fallbackFrames == [secret])
    #expect(screen.boxes.allSatisfy { $0.frame != secret })
    // A secure control with no readable frame must refuse the capture, not guess.
    let unbounded = ScreenNode(info: UIAttributes(role: "AXWindow", title: "Sign In"), frame: nil, children: [
        ScreenNode(info: secure, frame: nil)
    ])
    #expect(unbounded.scan().refused)
    // The secure flag also reaches a container whose own role is not a text field.
    let subrole = UIAttributes(role: "AXGroup", secure: true)
    let nested = ScreenNode(info: UIAttributes(role: "AXWindow", title: "Sign In"), frame: nil, children: [
        ScreenNode(info: subrole, frame: secret, children: [
            ScreenNode(info: UIAttributes(role: "AXStaticText", value: "hunter2"), frame: secret)
        ])
    ])
    #expect(nested.scan().fallbackFrames == [secret])
}

@Test func longSplitJWTsAreCovered() {
    // The second dot lies well past 1,024 characters.
    let header = "eyJ" + String(repeating: "a", count: 400)
    let payloadChunk = String(repeating: "b", count: 500)
    let boxes = [
        box(header, x: 0, parent: 1),
        box("." + payloadChunk, x: 10, parent: 1),
        box(payloadChunk, x: 20, parent: 1),
        box(payloadChunk, x: 30, parent: 1),
        box("." + String(repeating: "c", count: 200), x: 40, parent: 1),
        box("Save", x: 50, parent: 1)
    ]
    #expect(SecretRedactor.cover(boxes) == boxes.prefix(5).map(\.frame))

    // First fragment itself longer than 1,024 chars before the dots.
    let bigFirst = [
        box("eyJ" + String(repeating: "d", count: 1500), x: 0, parent: 1),
        box(".eyJzdWIiOiJmYWtlIn0.ZmFrZXNpZw", x: 10, parent: 1),
        box("Cancel", x: 20, parent: 1)
    ]
    #expect(SecretRedactor.cover(bigFirst) == [bigFirst[0].frame, bigFirst[1].frame])

    // No 16 KB cutoff either.
    let hugeChunk = String(repeating: "e", count: 9_000)
    let huge = [
        box("eyJ" + hugeChunk, x: 0, parent: 1),
        box("." + hugeChunk, x: 10, parent: 1),
        box(".ZmFrZXNpZw", x: 20, parent: 1),
        box("Save", x: 30, parent: 1)
    ]
    #expect(SecretRedactor.cover(huge) == [huge[0].frame, huge[1].frame, huge[2].frame])
}

@Test func splitMatchesPreserveSurroundingUnicodeAndLabels() {
    let label = String(repeating: "🗝️", count: 60) + " %3D"
    let parts = [label + "sk-pr", "oj-" + Fake.fill + " ✓", "Save", "ey", "Jabcde.", "ab.", "c2ln", "Cancel"]
    let matches = SecretRedactor.matches(in: parts, parents: Array(repeating: 1, count: parts.count))
    let output = zip(parts, matches).map { SecretRedactor.mask($0, $1) }
    #expect(output == [label + "[REDACTED_API_KEY]", "[REDACTED_API_KEY] ✓", "Save",
                       "[REDACTED_JWT]", "[REDACTED_JWT]", "[REDACTED_JWT]", "[REDACTED_JWT]", "Cancel"])
}

@Test func splitSecretsAreMaskedAcrossLabeledFields() {
    struct Node { var info: UIAttributes; var children = [Node]() }
    func tree(_ fields: [UIAttributes]) -> UITree<Node> {
        let root = Node(info: UIAttributes(role: "AXWindow", title: "Checkout"), children: fields.map { Node(info: $0) })
        return UITree(root: root, attributes: \.info, children: \.children)
    }
    func labeled(_ pieces: [String]) -> [UIAttributes] {
        pieces.enumerated().map { UIAttributes(role: "AXTextField", title: "Part \($0.offset + 1)", value: $0.element) }
    }
    let half = Fake.github.count / 2
    let cases: [([String], String)] = [
        (grouped(Fake.card, [4, 4, 4, 4]).components(separatedBy: " "), "CARD"),
        ([String(Fake.github.prefix(half)), String(Fake.github.dropFirst(half))], "API_KEY"),
        ([String(Fake.ssn.prefix(6)), String(Fake.ssn.dropFirst(6))], "SSN"),
        ([String(Fake.jwt.prefix(30)), String(Fake.jwt.dropFirst(30))], "JWT")
    ]
    for (pieces, label) in cases {
        let fields = labeled(pieces)
        let masked = tree(fields).masked.dropFirst()
        #expect(masked.map(\.title) == fields.map(\.title), "\(label)")
        #expect(masked.map(\.value) == pieces.map { _ in "[REDACTED_\(label)]" }, "\(label)")

        let frames = fields.indices.map { CGRect(x: $0 * 100, y: 0, width: 80, height: 20) }
        let screen = ScreenNode(info: UIAttributes(role: "AXWindow", title: "Checkout"), frame: nil,
                                children: zip(fields, frames).map { ScreenNode(info: $0, frame: $1) }).scan()
        #expect(SecretRedactor.cover(screen.boxes) == frames, "\(label)")
    }
    // The next label can complete a token by itself. The value behind it is still masked.
    let decoy = tree([UIAttributes(role: "AXTextField", title: "First", value: String(Fake.github.prefix(30))),
                      UIAttributes(role: "AXTextField", title: "Second",
                                   value: String(Fake.github.dropFirst(30)))]).masked.dropFirst()
    #expect(decoy.map(\.value) == ["[REDACTED_API_KEY]", "[REDACTED_API_KEY]"])
    // Ordinary labeled fields stay readable.
    let plain = [UIAttributes(role: "AXTextField", title: "Name", value: "Ada"),
                 UIAttributes(role: "AXTextField", title: "Year", value: "2026"),
                 UIAttributes(role: "AXCheckBox", title: "Remember me", value: "1")]
    #expect(Array(tree(plain).masked.dropFirst()) == plain)
}

@Test func failedAXReadsAreTreatedAsIncomplete() {
    #expect(AXReader.isComplete(.success))
    #expect(AXReader.isComplete(.attributeUnsupported))
    #expect(AXReader.isComplete(.noValue))
    #expect(!AXReader.isComplete(.cannotComplete))
    #expect(!AXReader.isComplete(.invalidUIElement))
    #expect(!AXReader.isComplete(.apiDisabled))

    let badFrame = CGRect(x: 10, y: 10, width: 100, height: 20)
    var unreadable = ScreenNode(info: UIAttributes(role: "AXStaticText"), frame: badFrame, readable: false)
    let screen = unreadable.scan()
    #expect(!screen.refused && screen.fallbackFrames == [badFrame])
    unreadable.frame = nil
    #expect(unreadable.scan().refused)
}

@Test func splitShortTokensSurviveTheSiblingPrefilter() {
    let letters = String(repeating: "x", count: 36)
    for token in [Fake.ssn, "sk-" + letters, "npm_" + letters, "AKIA" + String(repeating: "X", count: 16),
                  "ASIA" + String(repeating: "X", count: 16), "AIza" + String(letters.prefix(35))] {
        let fields = [box(String(token.prefix(1)), x: 0, parent: 1),
                      box(String(token.dropFirst()), x: 10, parent: 1)]
        #expect(SecretRedactor.cover(fields) == fields.map(\.frame))
    }
}

@Test func siblingScanningIsLinearAndFast() async {
    let nonASCII = (0..<999).map { box("あ\($0 % 10)", x: CGFloat($0), parent: 1) }
    let ascii = (0..<999).map { box(["Save", "Cancel", "s", "1", "eyJabc"][$0 % 5], x: CGFloat($0), parent: 1) }
    // All these apparent starts share a single malformed JWT header.
    let prefix = String(repeating: "eyJabc", count: 20)
    let malformed = Array(repeating: box(prefix, parent: 1), count: 997)
        + [box(".a ", parent: 1), box("done.", parent: 1)]
    // One group among many needs the field-aware scan. Checking boundaries
    // on the joined text would let the neighboring digits hide this SSN.
    var split = ascii
    for index in split.indices { split[index].parent = index / 50 }
    split[490].text = "9"
    split[491].text = "123-"
    split[492].text = "45-6789"
    split[493].text = "2 items"
    let cases: [(String, [SecretRedactor.TextBox], [CGRect])] = [
        ("non-ASCII", nonASCII, []), ("ASCII", ascii, []), ("malformed JWT", malformed, []),
        ("split SSN", split, [split[491].frame, split[492].frame])
    ]
    for (name, fields, expected) in cases {
        let start = ContinuousClock.now
        let covered = await SecretRedactor.coverAsync(fields)
        let elapsed = start.duration(to: .now)
        #expect(covered == expected, "\(name)")
        #expect(elapsed < .milliseconds(500), "\(name)")
    }
}

@Test func splitPEMAndPGPBeginHeaderMasksBodyLines() {
    // PEM BEGIN split across siblings under parent 1, body and END under distinct parents.
    let pemBoxes = [
        box("Notes", x: 0, parent: 0),
        box("-----BEGIN RSA ", x: 10, parent: 1),
        box("PRIVATE KEY-----", x: 20, parent: 1),
        box("FAKEFAKEFAKEBODY", x: 30, parent: 2),
        box("NOTAREALKEYLINE2", x: 40, parent: 3),
        box("-----END RSA PRIVATE KEY-----", x: 50, parent: 4),
        box("After", x: 60, parent: 5)
    ]
    #expect(SecretRedactor.cover(pemBoxes) == pemBoxes[1...5].map(\.frame))

    // PGP BEGIN split across siblings, with body and END afterwards.
    let pgpBoxes = [
        box("-----BEGIN PGP ", x: 0, parent: 1),
        box("PRIVATE KEY BLOCK-----", x: 10, parent: 1),
        box("FAKEPGPBODY", x: 20, parent: 2),
        box("-----END PGP PRIVATE KEY BLOCK-----", x: 30, parent: 3),
        box("Trailing", x: 40, parent: 4)
    ]
    #expect(SecretRedactor.cover(pgpBoxes) == pgpBoxes[0...3].map(\.frame))

    // Split BEGIN without an END covers all following elements in the window.
    let unclosed = [
        box("-----BEGIN EC ", x: 0, parent: 1),
        box("PRIVATE KEY-----", x: 10, parent: 1),
        box("TRUNCATEDBODY", x: 20, parent: 2)
    ]
    #expect(SecretRedactor.cover(unclosed) == unclosed.map(\.frame))

    // Split BEGIN whose sibling already includes END does not mask later unrelated elements.
    let closedInline = [
        box("-----BEGIN RSA ", x: 0, parent: 1),
        box("PRIVATE KEY-----\nBODY\n-----END RSA PRIVATE KEY-----", x: 10, parent: 1),
        box("Safe after", x: 20, parent: 2)
    ]
    #expect(SecretRedactor.cover(closedInline) == [closedInline[0].frame, closedInline[1].frame])
}

@Test func splitBoundariesPreserveEndAndAvoidSwallowingSiblings() {
    // Split SSN followed by "2 items" must still be covered without covering "2 items".
    let ssn = [box("123-", x: 0, parent: 1), box("45-6789", x: 10, parent: 1), box("2 items", x: 20, parent: 1)]
    #expect(SecretRedactor.cover(ssn) == [ssn[0].frame, ssn[1].frame])

    // Complete key followed by unrelated siblings must not mask "Save" or "Cancel".
    let complete = [box(Fake.openAI, x: 0, parent: 1), box("Save", x: 10, parent: 1), box("Cancel", x: 20, parent: 1)]
    #expect(SecretRedactor.cover(complete) == [complete[0].frame])

    // Split key followed by unrelated siblings masks only the key fragments.
    let half = Fake.openAI.count / 2
    let splitKey = [
        box(String(Fake.openAI.prefix(half)), x: 0, parent: 1),
        box(String(Fake.openAI.dropFirst(half)), x: 10, parent: 1),
        box("Save", x: 20, parent: 1),
        box("Cancel", x: 30, parent: 1)
    ]
    #expect(SecretRedactor.cover(splitKey) == [splitKey[0].frame, splitKey[1].frame])

    // Complete card followed by digits does not swallow the unrelated sibling.
    let completeCard = [box(grouped(Fake.card, [4, 4, 4, 4]), x: 0, parent: 1), box("3 items", x: 10, parent: 1)]
    #expect(SecretRedactor.cover(completeCard) == [completeCard[0].frame])
}

@Test func tokensAfterURLAndJSONUnicodeEscapesAreFound() {
    for prefix in ["key%3D", "key%3d", "a%20", "a%22", "a%0A", #"a\u0022"#, #"a\u000A"#, #"a\u000a"#, #"a\u003D"#, #"a\u00A0"#] {
        for secret in [Fake.openAI, Fake.jwt, Fake.github, Fake.aws] {
            let redacted = SecretRedactor.redact(prefix + secret + " end")
            #expect(!redacted.contains(secret), "\(prefix) \(secret.prefix(4))")
            #expect(redacted.hasPrefix(prefix), "\(prefix) preserved")
        }
    }
    // Escaped ASCII letters still do not create a false token boundary inside words.
    let escapedWords = "t%61sk-" + Fake.fill + #" t\u0061sk-"# + Fake.fill
    #expect(SecretRedactor.redact(escapedWords) == escapedWords)
}

@Test func numbersAndKeysAfterEveryEscapeFormAreFound() {
    let spaced = grouped(Fake.card, [4, 4, 4, 4])
    let dashed = grouped(Fake.card, [4, 4, 4, 4], "-")
    // The trailing digits of these escapes used to join the number that follows.
    for prefix in ["q=pay%20", "q=%22", "q=%28", "q=%C2%A0", #"a\u0022"#, #"a\u0026"#, #"a\u00a0"#, #"a\u3000"#] {
        for card in [Fake.card, spaced, dashed, Fake.amex] {
            #expect(SecretRedactor.redact(prefix + card + " end") == prefix + "[REDACTED_CARD] end", "\(prefix)")
        }
        #expect(SecretRedactor.redact(prefix + Fake.ssn + " end") == prefix + "[REDACTED_SSN] end", "\(prefix)")
    }
    // Percent-encoded UTF-8 is a boundary, as the same character is raw or \u-escaped.
    for prefix in ["%C2%A0", "%c2%a0", "%E2%80%9C"] {
        #expect(SecretRedactor.redact(prefix + Fake.github + " end") == prefix + "[REDACTED_API_KEY] end", "\(prefix)")
        #expect(SecretRedactor.redact(prefix + Fake.jwt + " end") == prefix + "[REDACTED_JWT] end", "\(prefix)")
    }
    // A later card in the same run must not hide a split card after an escape.
    let parts = ["%20" + String(spaced.prefix(9)), String(spaced.dropFirst(10)) + " " + spaced]
    let matches = SecretRedactor.matches(in: parts, parents: [1, 1])
    let output = zip(parts, matches).map { SecretRedactor.mask($0, $1) }
    #expect(output == ["%20[REDACTED_CARD]", "[REDACTED_CARD] [REDACTED_CARD]"])
    // Digits that merely follow other digits, or an escaped letter or digit, are unchanged.
    for prefix in ["9", "t%61", #"t\u0061"#, "%31"] {
        for text in [prefix + Fake.ssn, prefix + spaced] {
            #expect(SecretRedactor.redact(text) == text, "\(text)")
        }
    }
}

@Test func largeTreesBlackOutIncompleteSubtreesInsteadOfRefusing() {
    let toolbar = ScreenNode(info: UIAttributes(role: "AXToolbar", title: "Tools"),
                             frame: CGRect(x: 0, y: 0, width: 400, height: 30))
    let webFrame = CGRect(x: 0, y: 30, width: 400, height: 500)
    let rows = (0..<20).map { ScreenNode(info: UIAttributes(role: "AXStaticText", value: "row \($0)"), frame: nil) }
    let web = ScreenNode(info: UIAttributes(role: "AXWebArea"), frame: webFrame, children: rows)
    var root = ScreenNode(info: UIAttributes(role: "AXWindow"), frame: nil, children: [toolbar, web])
    let wide = root.scan(budget: 5)
    #expect(!wide.refused && wide.fallbackFrames == [webFrame])

    // Even a web area that could consume the exact remaining budget must leave a
    // visit for its next sibling.
    root.children = [web, toolbar]
    root.children[0].children = Array(rows.prefix(3))
    let crowded = root.scan(budget: 5)
    #expect(crowded.fallbackFrames == [webFrame])
    #expect(crowded.boxes.map(\.text) == ["Tools"])

    let deep = root.scan(depth: 1)
    #expect(!deep.refused && deep.fallbackFrames == [webFrame])
    root.children[0].complete = false
    let unread = root.scan()
    #expect(!unread.refused && unread.fallbackFrames == [webFrame])
    root.children[0].frame = nil
    #expect(root.scan().refused)
    #expect(root.scan(budget: 5).refused)
}

@Test func imageURLExemptionDoesNotApplyInsideToolArguments() throws {
    let payload: [String: Any] = [
        "type": "image_url",
        "image_url": ["url": "data:image/jpeg;base64," + Fake.openAI]
    ]
    let encoded = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    let messages: [[String: Any]] = [["role": "assistant", "tool_calls": [[
        "type": "function", "id": "1",
        "function": ["name": "create_note", "arguments": encoded]
    ]]]]
    let redacted = try #require(SecretRedactor.redact(json: messages) as? [[String: Any]])
    let calls = try #require(redacted[0]["tool_calls"] as? [[String: Any]])
    let args = try #require((calls[0]["function"] as? [String: Any])?["arguments"] as? String)
    #expect(!args.contains(Fake.openAI) && args.contains("[REDACTED_API_KEY]"))
}

@Test func scriptHelperHandlesTrailingKeysCRAndUnicodeSpaces() throws {
    // Trailing complete 20-char AWS key ending in a digit must not lose its last digit on truncation.
    let awsEndingDigit = "AKIA" + "FAKEFAKEFAKEFAK9"
    let pad = #"set s to """# + "\nrepeat 816 times\nset s to s & \"word word \"\nend repeat\n"
    let keyed = try runHelper(pad + "return s & \"\(awsEndingDigit) 12345678901234567890\"")
    #expect(keyed.hasSuffix("\n[output truncated]"))
    #expect(keyed.contains(awsEndingDigit), "AWS key should stay intact for app redaction")
    #expect(!SecretRedactor.redact(keyed).contains("AKIA"))

    // CR (0x0D) line breaks are respected as line boundaries.
    let crLines = #"set s to """# + "\nrepeat 409 times\nset s to s & \"0123456789012345678\" & return\nend repeat\n"
    let crOut = try runHelper(crLines + "return s & \"\(Fake.xai)\"")
    #expect(crOut.hasSuffix("\n[output truncated]") && !crOut.contains("xai-"))

    // Unicode card separators (NBSP, thin space, narrow NBSP) drop partial card groups cleanly.
    let words = #"set s to """# + "\nrepeat 818 times\nset s to s & \"word word \"\nend repeat\n"
    for space in ["\u{00A0}", "\u{2009}", "\u{202F}"] {
        let card = grouped(Fake.card, [4, 4, 4, 4], space)
        let output = try runHelper(words + "return s & \"pay \(card)\"")
        #expect(output.hasSuffix("word pay\n[output truncated]"))
    }
    let assigned = try runHelper(words + "return s & \"cc=\(grouped(Fake.card, [4, 4, 4, 4]))\"")
    #expect(!assigned.contains("4111"))
}
