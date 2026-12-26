import AppKit
import SwiftUI
import Testing
@testable import TandemApp
@testable import TandemCore

@MainActor
struct Round3Evidence {
    @Test func capture() async throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let label = try #require(ProcessInfo.processInfo.environment["ROUND3_LABEL"])
        try #require(label == "before" || label == "after")
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["ROUND3_OUTPUT"]))
        let provider = try LoopbackProvider()
        var settings = TandemCore.Settings()
        settings.baseURL = try await provider.start()
        settings.allowedTools = ["wait"]
        settings.streaming = false
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings")
        let app = AppModel(defaults: defaults)
        defer {
            app.stop()
            app.hidePanel()
            provider.stop()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        app.goal = "Show me where to find Page Layout"
        app.submit()
        let deadline = ContinuousClock.now + .seconds(5)
        while provider.requests.isEmpty && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(app.isRunning && provider.requests.count == 1)
        let size = CGSize(width: 560, height: 364)
        let host = NSHostingView(rootView: PanelView(model: app)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color(red: 0.17, green: 0.19, blue: 0.22)))
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(700))
        try #require(app.isRunning)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1120, pixelsHigh: 728,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: root.appending(path: "panel-\(label).png"))
        let colors = label == "before" ? "" : ##","text_color":"#FFEC80","background_color":"#17458B""##
        let json = """
        {"marks":[{"kind":"circle","x":375,"y":146,"width":140,"height":56,"text":"Page Layout"},
        {"kind":"arrow","from_x":176,"from_y":245,"x":358,"y":185,"text":"Open this tab"},
        {"kind":"label","x":177,"y":109,"text":"1. Choose Page Layout"\(colors)}]}
        """
        guard case .annotate(let requests, _) = try TandemCore.Tool.decode(name: "annotate", arguments: json) else {
            throw URLError(.cannotParseResponse)
        }
        let marks = try requests.map { try $0.resolve { _ in .zero } }
        let display = AnnotationDisplay(frame: CGRect(x: 0, y: 0, width: 640, height: 360), primaryMaxY: 360)
        let image = ImageRenderer(content: AnnotationCanvas(marks: marks, display: display)
            .frame(width: 640, height: 360).background(Color(red: 0.84, green: 0.87, blue: 0.91)))
        image.scale = 2
        let rep = NSBitmapImageRep(cgImage: try #require(image.cgImage))
        let output = try #require(rep.representation(using: .png, properties: [:]))
        try output.write(to: root.appending(path: "annotations-\(label).png"))
    }
}
