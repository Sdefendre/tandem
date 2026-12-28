import AppKit
import SwiftUI
import Testing
@testable import TandemApp
@testable import TandemCore

private final class Reply: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let body = #"""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"type_text","arguments":"{\"text\":\"Draft\"}"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","type":"function","function":{"name":"wait","arguments":"{\"milliseconds\":100}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        """# + "\n"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
private final class Editor: Executor {
    func context(for action: Action) -> String { "Example editor" }
    func execute(_ action: Action) async throws -> ActionResult {
        Issue.record("No action should run")
        throw CancellationError()
    }
}

@MainActor
struct StreamEvidence {
    @Test func capture() async throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let label = try #require(ProcessInfo.processInfo.environment["STREAM_LABEL"])
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["STREAM_OUTPUT"]))
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let app = AppModel(defaults: try #require(UserDefaults(suiteName: suite)))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Reply.self]
        let chat = try ChatPlanner(goal: "Type Draft, then pause", settings: .init(), apiKey: "",
                                   session: URLSession(configuration: config), onEvent: app.record)
        let ok = await AgentLoop.run(planner: chat, executor: Editor(), settings: .init(),
                                     onEvent: app.record, confirm: { _, _, _ in false })
        #expect(!ok)
        print(label, app.trail.map(\.title))
        for (width, height) in [(1280, 800), (390, 844)] {
            let size = CGSize(width: width, height: height)
            let host = NSHostingView(rootView: PanelView(model: app)
                .scaleEffect(min(1, (size.width - 16) / 560))
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.15, green: 0.16, blue: 0.19)))
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(400))
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: root.appending(path: "\(label)-\(width)x\(height).png"))
        }
    }
}
