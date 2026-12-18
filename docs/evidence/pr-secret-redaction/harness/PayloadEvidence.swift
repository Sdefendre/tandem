// Evidence harness, not part of the package. Copy into Tests/TandemCoreTests on main and on the
// branch, start capture_server.py, then run:
//   EVIDENCE_DIR=/tmp/out EVIDENCE_LABEL=before swift test --filter evidencePayload
// It sends one real request through ChatPlanner.next() to the loopback server and renders the body.
import AppKit
import Foundation
import Testing
@testable import TandemCore

// Fake secrets only: fixed filler and public test card numbers.
private let filler = String(repeating: "FAKE0", count: 8)
private let fakeOpenAI = "sk-" + "proj-" + filler
private let fakeXAI = "xai-" + filler
private let fakeGitHub = "ghp" + "_" + filler
private let fakeAWS = "AKIA" + "FAKEFAKEFAKEFAKE"
private let fakeJWT = "eyJ" + "hbGciOiJub25lIn0.eyJzdWIiOiJmYWtlIn0.ZmFrZXNpZ25hdHVyZQ"
private let fakePEM = "-----BEGIN RSA " + "PRIVATE KEY-----\nFAKEFAKEFAKE\nNOTAREALKEY\n-----END RSA " + "PRIVATE KEY-----"

@Test @MainActor func evidencePayload() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let directory = environment["EVIDENCE_DIR"], let label = environment["EVIDENCE_LABEL"] else { return }
    var settings = Settings()
    settings.baseURL = "http://127.0.0.1:18799/v1"
    settings.vision = true
    settings.instructions = "My xAI key is " + fakeXAI
    let planner = try ChatPlanner(goal: "Paste \(fakeOpenAI) into Settings and pay with 4111 1111 1111 1111",
                                  settings: settings, apiKey: "")
    let call = #"{"type":"function","id":"1","function":{"name":"get_ui_tree","arguments":"{}"}}"#
    _ = try planner.consume(Data(#"{"choices":[{"message":{"role":"assistant","tool_calls":[\#(call)]}}]}"#.utf8))
    planner.observe(ActionResult("""
    TextEdit (4242)
    [e1] AXWindow "notes.txt"
     [e2] AXTextArea "GITHUB_TOKEN=\(fakeGitHub)\\nAWS_ACCESS_KEY_ID=\(fakeAWS)\\nSSN 123-45-6789, card 3782 822463 10005\\nsession \(fakeJWT)\\nMeeting 2026-12-16, call (555) 123-4567, order 1234567890"
    \(fakePEM)
    """, image: Data([0xFF, 0xD8, 0xFF, 0xD9])))
    _ = try await planner.next()
    let body = try Data(contentsOf: URL(filePath: directory).appending(path: "\(label)-body.json"))
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    var messages = try #require(json["messages"] as? [[String: Any]])
    if let rules = messages[0]["content"] as? String {
        messages[0]["content"] = "<fixed rules elided> … " + (rules.components(separatedBy: "\n").last ?? "")
    }
    let shown = try JSONSerialization.data(withJSONObject: ["messages": messages],
                                           options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let title = "\(label.uppercased()): request body Tandem sent to the provider (tools list omitted)"
    try renderEvidence(title: title, text: String(decoding: shown, as: UTF8.self),
                       to: URL(filePath: directory).appending(path: "\(label)-payload.png"))
}

/// Renders monospaced text into a fixed 1440×900 PNG.
func renderEvidence(title: String, text: String, to url: URL) throws {
    let (width, height) = (1440, 900)
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        .draw(in: CGRect(x: 24, y: 18, width: width - 48, height: 30))
    NSAttributedString(string: text, attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .paragraphStyle: paragraph
    ]).draw(in: CGRect(x: 24, y: 60, width: width - 48, height: height - 80))
    NSGraphicsContext.current = nil
    let image = try #require(context.makeImage())
    try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
}
