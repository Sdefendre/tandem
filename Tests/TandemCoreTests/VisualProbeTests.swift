import AppKit
import CoreImage
import Testing
@testable import TandemCore

/// Synthetic inputs only. No screen capture, desktop events, or user settings.
@MainActor
struct VisualProbeTests {
    private let renderer = CIContext(options: [.useSoftwareRenderer: true])

    private func fixture(edge: Int, digits: String?, green: Int?, row: Int) throws -> Data {
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: edge, pixelsHigh: edge,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: image))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let side = CGFloat(edge)
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: side, height: side)).fill()
        if let digits {
            let text = NSAttributedString(string: digits, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: side / 3, weight: .bold),
                .foregroundColor: NSColor.black
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        } else {
            for i in 0..<3 {
                (green == i ? NSColor.green : NSColor.red).setFill()
                // Vary the row so repeated labels never reuse a JPEG within a run.
                let x = (CGFloat(i) + 0.5) * side / 3
                NSBezierPath(ovalIn: NSRect(x: x - side / 8, y: side * CGFloat(2 + row) / 16,
                                            width: side / 4, height: side / 4)).fill()
            }
        }
        context.flushGraphics()
        var output = image
        if digits != nil {
            // Smooth the sharp synthetic glyph edges at both sizes. Keep the full
            // pixel grid so the probe still measures recognition at the requested edge.
            let source = CIImage(cgImage: try #require(image.cgImage))
            let smoothed = source.clampedToExtent().applyingGaussianBlur(sigma: 0.5)
            let raster = try #require(renderer.createCGImage(smoothed, from: source.extent))
            output = NSBitmapImageRep(cgImage: raster)
        }
        return try #require(output.representation(using: .jpeg, properties: [.compressionFactor: 0.75]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_VISUAL_PROBE"] == "1"))
    func syntheticRecognition() async throws {
        var settings = Settings()
        settings.liveVision = true
        settings.vision = true
        settings.baseURL = "http://127.0.0.1:18652/v1"
        settings.model = "local-vlm"
        let client = try ChatTransport(settings: settings, apiKey: "")
        let labels = ["left", "center", "right"]
        for edge in [224, 448] {
            for numbers in [true, false] {
                let expected = numbers ? ["613", "287", "904", "356", "520", "839", "472", "195"] :
                    ["right", "none", "left", "center", "left", "none", "center", "right"]
                let prompt = numbers ? "Read the three digits. Reply only with those digits." :
                    "Which circle is green? Reply with exactly one word: left, center, right, or none."
                var times = [Double]()
                var correct = 0
                for (row, answer) in expected.enumerated() {
                    let jpeg = try fixture(edge: edge, digits: numbers ? answer : nil,
                                           green: labels.firstIndex(of: answer), row: row)
                    let content: [[String: Any]] = [["type": "text", "text": prompt], ChatTransport.image(jpeg)]
                    let start = DispatchTime.now().uptimeNanoseconds
                    let data = try await client.send(["model": settings.model, "temperature": 0, "max_tokens": 12,
                                                       "messages": [["role": "user", "content": content]]])
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    times.append(ms)
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    let choices = json?["choices"] as? [[String: Any]]
                    let message = choices?.first?["message"] as? [String: Any]
                    let value = try #require(message?["content"] as? String)
                    let match = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == answer
                    if match { correct += 1 }
                    print("edge=\(edge) expected=\(answer) correct=\(match) ms=\(Int(ms))")
                }
                let median = try #require(VisionBenchmark.medians(times.map { ["ms": $0] })["ms"])
                print("summary edge=\(edge) digits=\(numbers) correct=\(correct)/\(expected.count) median_ms=\(Int(median.rounded()))")
                if numbers {
                    #expect(correct == expected.count, "Incorrect digit readings at \(edge) px")
                } else {
                    #expect(correct > 0, "No correct responses in this group")
                }
            }
        }
    }
}
