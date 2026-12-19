import Darwin
import Foundation
import MCP
import Testing

/// Run the real CLI in a child so descriptor changes and LoggingSystem.bootstrap stay isolated.
private final class StdioProcess {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), diagnostics = Pipe()
    private let exited = DispatchSemaphore(value: 0)

    init(_ flags: [String]) throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized
        process.executableURL = root.appending(path: ".build/debug/tandem")
        process.arguments = ["mcp"] + flags
        process.standardInput = input
        process.standardOutput = output
        process.standardError = diagnostics
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    func send(_ method: String, _ params: Value = [:], id: Int? = nil) throws {
        var request: [String: Value] = ["jsonrpc": "2.0", "method": .string(method), "params": params]
        if let id { request["id"] = .int(id) }
        var frame = try JSONEncoder().encode(request)
        frame.append(10)
        try input.fileHandleForWriting.write(contentsOf: frame)
    }

    /// Read exactly one newline-delimited JSON-RPC frame, with a bounded wait on a broken server.
    func receive(_ id: Int, error: Bool = false) throws -> [String: Value] {
        let pipe = output.fileHandleForReading
        var descriptor = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var frame = Data()
        repeat {
            let ready = poll(&descriptor, 1, 10_000)
            try #require(ready > 0, "Timed out waiting for JSON-RPC")
            let data = pipe.availableData
            try #require(!data.isEmpty && frame.count < 1_000_000)
            frame.append(data)
        } while !frame.contains(10)
        try #require(frame.firstIndex(of: 10) == frame.count - 1)
        let message = try JSONDecoder().decode([String: Value].self, from: frame)
        #expect(message["jsonrpc"] == "2.0")
        #expect(message["id"] == .int(id))
        #expect(message[error ? "result" : "error"] == nil)
        return try #require(message[error ? "error" : "result"]?.objectValue)
    }

    func finish(status: Int32 = 0) throws -> String {
        try input.fileHandleForWriting.close()
        let finished = exited.wait(timeout: .now() + 10)
        try #require(finished == .success)
        #expect(process.terminationStatus == status)
        let extra = try output.fileHandleForReading.readToEnd() ?? Data()
        #expect(extra.isEmpty)
        return String(decoding: try diagnostics.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    }
}

struct StdioTests {
    @Test(arguments: [false, true])
    func handshakeFilteringCallsAndLogging(vision: Bool) throws {
        let server = try StdioProcess(["--tools", "wait,done,screenshot"] + (vision ? ["--vision"] : []))
        // Strict mode warns about this notification. Neither the warning nor metadata may reach stdout.
        try server.send("notifications/ignored-local-nonce")
        try server.send("initialize", [
            "protocolVersion": "2025-11-25", "capabilities": [:],
            "clientInfo": ["name": "TandemPipeTest", "version": "1"]
        ], id: 1)
        let initialized = try server.receive(1)
        #expect(initialized["serverInfo"]?.objectValue?["name"] == "tandem")
        #expect(initialized["capabilities"]?.objectValue?["tools"] != nil)
        try server.send("notifications/initialized")
        try server.send("tools/list", id: 2)
        let listed = try server.receive(2)
        let names = try #require(listed["tools"]?.arrayValue).map { try #require($0.objectValue?["name"]?.stringValue) }
        #expect(Set(names) == (vision ? ["wait", "screenshot"] : ["wait"]))

        try server.send("tools/call", ["name": "wait", "arguments": ["milliseconds": 1]], id: 3)
        let waited = try server.receive(3)
        #expect(waited["content"] == [["type": "text", "text": "Waited."]])
        #expect(waited["isError"] != true)

        let rejected: [Value] = [
            ["name": "done"], ["name": "unknown"], ["name": "list_apps"],
            ["name": "wait", "arguments": ["milliseconds": false]],
            ["name": "wait", "arguments": ["wrong shape"]]
        ]
        for (offset, params) in rejected.enumerated() {
            try server.send("tools/call", params, id: 4 + offset)
            let error = try server.receive(4 + offset, error: true)
            #expect(error["code"] == -32602)
        }
        let stderr = try server.finish()
        #expect(stderr.contains("tandem.mcp [warning]"))
        #expect(!stderr.contains("ignored-local-nonce"))
    }

    @Test func helpAndUsageErrorsNeverWriteStdout() throws {
        let help = try StdioProcess(["--help"]).finish()
        #expect(help.contains("tandem mcp [--tools NAME,NAME] [--vision]"))
        for flags in [["--tools"], ["--tools", "screenshot"], ["--tools", "done"], ["--tools", "wait,"],
                      ["--tools", "wait", "--tools", "open_app"], ["--unknown"]] {
            let message = try StdioProcess(flags).finish(status: 2)
            #expect(!message.isEmpty)
        }
    }
}
