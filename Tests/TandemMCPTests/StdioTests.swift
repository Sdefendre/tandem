import Darwin
import Foundation
import MCP
import Testing

/// SwiftPM may run a test bundle or a standalone test executable. Stay beside
/// the active products even for release builds and custom scratch paths.
func buildProduct(_ name: String) throws -> URL {
    let bundle = Bundle(for: StdioProcess.self)
    let directories = [bundle.bundleURL.deletingLastPathComponent(),
                       Bundle.main.executableURL?.deletingLastPathComponent()]
    let candidates = directories.compactMap { $0?.appending(path: name) }
    return try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) })
}

/// Run the real CLI in a child so descriptor changes and LoggingSystem.bootstrap stay isolated.
private final class StdioProcess {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), diagnostics = Pipe()
    private let exited = DispatchSemaphore(value: 0)

    init(_ flags: [String]) throws {
        process.executableURL = try buildProduct("tandem")
        process.arguments = ["mcp"] + flags
        process.standardInput = input
        process.standardOutput = output
        process.standardError = diagnostics
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
    }

    deinit {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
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

    func initialize() throws {
        try send("initialize", [
            "protocolVersion": "2025-11-25", "capabilities": [:],
            "clientInfo": ["name": "TandemPipeTest", "version": "1"]
        ], id: 1)
        let initialized = try receive(1)
        #expect(initialized["serverInfo"]?.objectValue?["name"] == "tandem")
        #expect(initialized["capabilities"]?.objectValue?["tools"] != nil)
        try send("notifications/initialized")
    }

    func finish(status: Int32 = 0, signal: Int32? = nil) throws -> String {
        if let signal {
            try #require(kill(process.processIdentifier, signal) == 0)
        } else {
            try input.fileHandleForWriting.close()
        }
        let finished = exited.wait(timeout: .now() + 4)
        try #require(finished == .success)
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == status)
        let extra = try output.fileHandleForReading.readToEnd() ?? Data()
        #expect(extra.isEmpty)
        return String(decoding: try diagnostics.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    }
}

struct StdioTests {
    @Test(arguments: [false, true])
    func handshakeFilteringCallsAndLogging(vision: Bool) throws {
        let server = try StdioProcess(["--tools", "wait,done,get_ui_tree,screenshot"] + (vision ? ["--vision"] : []))
        // Strict mode warns about this notification. Neither the warning nor metadata may reach stdout.
        try server.send("notifications/ignored-local-nonce")
        try server.initialize()
        try server.send("tools/list", id: 2)
        let listed = try server.receive(2)
        let names = try #require(listed["tools"]?.arrayValue).map { try #require($0.objectValue?["name"]?.stringValue) }
        #expect(Set(names) == (vision ? ["wait", "get_ui_tree", "screenshot"] : ["wait", "get_ui_tree"]))

        try server.send("tools/call", ["name": "wait", "arguments": ["milliseconds": 1]], id: 3)
        let waited = try server.receive(3)
        #expect(waited["content"] == [["type": "text", "text": "Waited."]])
        #expect(waited["isError"] != true)

        let rejected: [Value] = [
            ["name": "done"], ["name": "unknown"], ["name": "list_apps"],
            ["name": "wait"], ["name": "wait", "arguments": ["milliseconds": false]],
            ["name": "wait", "arguments": ["wrong shape"]]
        ]
        for (offset, params) in rejected.enumerated() {
            try server.send("tools/call", params, id: 4 + offset)
            let error = try server.receive(4 + offset, error: true)
            #expect(error["code"] == -32602)
        }
        for value in [0, 5001] {
            let id = 10 + value
            try server.send("tools/call", ["name": "wait", "arguments": ["milliseconds": .int(value)]], id: id)
            let failure = try server.receive(id)
            #expect(failure["isError"] == true)
            #expect(failure["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue?.contains("5000") == true)
        }
        let stderr = try server.finish()
        #expect(stderr.contains("tandem.mcp [warning]"))
        #expect(!stderr.contains("ignored-local-nonce"))
    }

    @Test(arguments: ["press", "set_value", "highlight", "screenshot"])
    func rejectsToolsWithoutInspection(_ name: String) throws {
        let message = try StdioProcess(["--vision", "--tools", name]).finish(status: 2)
        #expect(message.contains(name) && message.contains("get_ui_tree"))
    }

    @Test(arguments: [SIGINT, SIGTERM])
    func signalsStopWithStdinStillOpen(_ signal: Int32) throws {
        let server = try StdioProcess(["--tools", "wait"])
        try server.initialize()
        try server.send("tools/call", ["name": "wait", "arguments": ["milliseconds": 5000]], id: 2)
        try server.send("ping", id: 3)
        _ = try server.receive(3)
        _ = try server.finish(signal: signal)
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
