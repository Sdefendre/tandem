// Compile with -Xswiftc -DBEFORE on main, which has no SecretRedactor.
// Both builds draw the same synthetic 2× window before JPEG encoding.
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
    var frames = [CGRect]()
    for (index, row) in rows.enumerated() {
        // A continuation run sits right after its sibling on the same line.
        let origin = row.label.isEmpty ? CGPoint(x: frames[index - 1].maxX, y: frames[index - 1].minY)
                                       : CGPoint(x: 200, y: 90 + CGFloat(index) * 40)
        let frame = CGRect(origin: origin, size: CGSize(width: CGFloat(row.value.count) * 8.5 + 8, height: 26))
        frames.append(frame)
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
    for (row, frame) in zip(rows, frames) {
        NSAttributedString(string: row.label, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            .draw(at: CGPoint(x: 60, y: frame.minY + 4))
        NSAttributedString(string: row.value, attributes: [.font: font]).draw(at: CGPoint(x: frame.minX + 4, y: frame.minY + 4))
    }
    NSGraphicsContext.current = nil
    let captured = try #require(context.makeImage())
    #if BEFORE
    let name = "before"
    let image = captured
    #else
    let name = "after"
    let boxes = zip(rows, frames).map { row, frame in
        SecretRedactor.TextBox(text: row.value, frame: frame, parent: row.parent)
    }
    let covered = try #require(SecretRedactor.cover(boxes))
    #expect(covered == [1, 2, 3, 6, 7].map { frames[$0] })
    let rects = try #require(SecretRedactor.pixels(covered, display: display, width: width, height: height))
    let image = try #require(SecretRedactor.blackout(captured, rects))
    #endif
    try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        .write(to: URL(filePath: directory).appending(path: "\(name)-screenshot.png"))
}
