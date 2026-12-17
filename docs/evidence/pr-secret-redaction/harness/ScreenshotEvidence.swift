// Evidence harness, not part of the package. Copy into Tests/TandemCoreTests on the branch with
// PayloadEvidence.swift, then run:
//   EVIDENCE_DIR=/tmp/out swift test --filter evidenceScreenshot
// It draws a synthetic window with fake secrets at known positions on a 2× (Retina) canvas, then runs
// the same SecretRedactor.cover → pixels → blackout steps that Input.capture applies before JPEG encoding.
// "before" is the image as captured, which is what main sends; "after" is what the branch sends.
import AppKit
import Foundation
import Testing
@testable import TandemCore

@Test func evidenceScreenshot() throws {
    guard let directory = ProcessInfo.processInfo.environment["EVIDENCE_DIR"] else { return }
    let filler = String(repeating: "FAKE0", count: 6)
    let key = "sk-" + "proj-" + filler
    // Text runs as Accessibility would report them, in global points. The last two rows split one
    // fake key across sibling elements, as some apps do for styled text.
    let rows: [(label: String, value: String, parent: Int)] = [
        ("Name", "Jane Example", 1), ("API key", key, 2), ("Card", "4111 1111 1111 1111", 3),
        ("SSN", "123-45-6789", 4), ("Phone", "(555) 123-4567", 5), ("Date", "2026-12-16", 6),
        ("Token (split)", "xai-" + "FAKE0FAKE0", 7), ("", "FAKE0FAKE0FAKE0FAKE0", 7)
    ]
    var boxes = [SecretRedactor.TextBox]()
    for (index, row) in rows.enumerated() {
        // A continuation run sits right after its sibling on the same line.
        let origin = row.label.isEmpty ? CGPoint(x: boxes[index - 1].frame.maxX, y: boxes[index - 1].frame.minY)
                                       : CGPoint(x: 200, y: 90 + CGFloat(index) * 40)
        let frame = CGRect(origin: origin, size: CGSize(width: CGFloat(row.value.count) * 8.5 + 8, height: 26))
        boxes.append(SecretRedactor.TextBox(text: row.value, frame: frame, parent: row.parent))
    }
    let display = CGRect(x: 0, y: 0, width: 720, height: 450)
    let (width, height) = (1440, 900)
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 2, y: -2) // draw in top-left points, as on a Retina display
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    NSColor(white: 0.93, alpha: 1).setFill()
    display.fill()
    NSColor.white.setFill()
    CGRect(x: 40, y: 30, width: 640, height: 390).fill()
    NSAttributedString(string: "Account settings (synthetic window, fake data)",
                       attributes: [.font: NSFont.boldSystemFont(ofSize: 16)]).draw(at: CGPoint(x: 60, y: 45))
    let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    for (row, box) in zip(rows, boxes) {
        NSAttributedString(string: row.label, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            .draw(at: CGPoint(x: 60, y: box.frame.minY + 4))
        NSAttributedString(string: row.value, attributes: [.font: font]).draw(at: CGPoint(x: box.frame.minX + 4, y: box.frame.minY + 4))
    }
    NSGraphicsContext.current = nil
    let captured = try #require(context.makeImage())
    let frames = try #require(SecretRedactor.cover(boxes))
    let rects = try #require(SecretRedactor.pixels(frames, display: display, width: width, height: height))
    let redacted = try #require(SecretRedactor.blackout(captured, rects))
    for (name, image) in [("before", captured), ("after", redacted)] {
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            .write(to: URL(filePath: directory).appending(path: "\(name)-screenshot.png"))
    }
}
