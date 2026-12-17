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
    let rects = SecretRedactor.pixels([CGRect(x: 120, y: 60, width: 10, height: 5)], display: display, width: width, height: height)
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
