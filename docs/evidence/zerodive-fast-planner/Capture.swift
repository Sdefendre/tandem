import Foundation
import Synchronization
import Testing
@testable import TandemCore

/// Install only on the test session. Capture the actual POST before any network I/O.
private final class Capture: URLProtocol, @unchecked Sendable {
    static let bodies = Mutex<[Data]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let body = try readBody()
            Self.bodies.withLock { $0.append(body) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let fixture = #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"type":"function","id":"a","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(fixture.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func readBody() throws -> Data {
        guard request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == nil
        else { throw URLError(.badURL) }
        if let data = request.httpBody { return data }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
            if count == 0 { return data }
            data.append(buffer, count: count)
        }
    }
}

@Test @MainActor func captureFastPlannerBodies() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["CAPTURE_DIR"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Capture.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let routed = "deepseek/deepseek-v4.1-flash-1214"
    for (label, base, model) in [
        ("direct", "https://api.deepseek.com", "deepseek-flash"),
        ("router", "https://openrouter.ai/api/v1", routed),
        ("loopback", "http://127.0.0.1:18642/v1", routed)
    ] {
        var settings = Settings()
        settings.baseURL = base
        settings.model = model
        settings.allowedTools = ["list_apps"]
        Capture.bodies.withLock { $0.removeAll() }
        let planner = try ChatPlanner(goal: "Which apps are open?", settings: settings, apiKey: "", session: session)
        try #require(try await planner.next() == .listApps)
        let bodies = Capture.bodies.withLock { $0 }
        try #require(bodies.count == 1)
        let data = bodies[0]
        try data.write(to: directory.appending(path: label + ".json"))
        print("\(label) \(data.count) bytes")
    }
}
