import AppKit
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

    /// An async command-line process doesn't run the normal NSApplication event loop.
    /// Check the actual server windows, independently of NSPanel.isVisible in the app.
    func floatingWindows() throws -> [CGRect] {
        let windows = try #require(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]])
        return windows.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? Int32 == process.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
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
    func toolAnnotations(restricted: Bool) throws {
        func hints(_ title: String, _ readOnly: Bool, _ destructive: Bool,
                   _ idempotent: Bool, _ openWorld: Bool) -> Value {
            ["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive),
             "idempotentHint": .bool(idempotent), "openWorldHint": .bool(openWorld)]
        }
        let expected: [String: Value] = [
            "open_folder": hints("Open Folder", false, false, false, true),
            "create_note": hints("Create Note", false, false, false, true),
            "open_url": hints("Open URL", false, false, false, true),
            "list_apps": hints("List Apps", true, false, true, true),
            "open_app": hints("Open App", false, false, false, true),
            "get_ui_tree": hints("Get UI Tree", true, false, true, true),
            "press": hints("Press Element", false, true, false, true),
            "set_value": hints("Set Value", false, true, false, true),
            "type_text": hints("Type Text", false, true, false, true),
            "key_combo": hints("Send Key Combination", false, true, false, true),
            "click_at": hints("Click at Position", false, true, false, true),
            "highlight": hints("Highlight Element", false, false, false, true),
            "annotate": hints("Annotate Screen", false, true, false, true),
            "clear_annotations": hints("Clear Annotations", false, true, true, false),
            "scroll": hints("Scroll", false, false, false, true),
            "screenshot": hints("Take Screenshot", true, false, true, true),
            "run_applescript": hints("Run AppleScript", false, true, false, true),
            "wait": hints("Wait", true, false, true, false),
        ]
        let subset = ["get_ui_tree", "screenshot", "annotate", "wait"]
        let server = try StdioProcess(["--vision"] + (restricted ? ["--tools", subset.joined(separator: ",")] : []))
        try server.initialize()
        try server.send("tools/list", id: 2)
        let tools = try #require(server.receive(2)["tools"]?.arrayValue)
        var remaining = restricted ? Set(subset) : Set(expected.keys)
        for tool in tools {
            let name = try #require(tool.objectValue?["name"]?.stringValue)
            try #require(remaining.remove(name) != nil, "Unexpected or duplicate tool: \(name)")
            let annotations = try #require(tool.objectValue?["annotations"], "Missing annotations for \(name)")
            #expect(annotations == expected[name], "\(name)")
        }
        #expect(remaining.isEmpty)
        _ = try server.finish()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_HIGHLIGHT_E2E"] == "1"))
    @MainActor func clearRemovesTheActualMCPWindows() async throws {
        let server = try StdioProcess(["--tools", "annotate,clear_annotations"])
        // WindowServer commits ordering asynchronously, including after the reply arrives.
        func waitForWindows(_ count: Int) async throws -> [CGRect] {
            let deadline = ContinuousClock.now + .seconds(2)
            var windows = try server.floatingWindows()
            while windows.count != count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                windows = try server.floatingWindows()
            }
            return windows
        }
        try server.initialize()
        let mark: Value = ["kind": "label", "x": 150, "y": 150, "text": "Tandem test"]
        try server.send("tools/call", ["name": "annotate", "arguments": ["marks": [mark]]], id: 2)
        #expect(try server.receive(2)["isError"] != true)
        let windows = try await waitForWindows(NSScreen.screens.count)
        #expect(windows.count == NSScreen.screens.count)
        #expect(windows.contains(CGDisplayBounds(CGMainDisplayID())))
        try server.send("tools/call", ["name": "clear_annotations"], id: 3)
        #expect(try server.receive(3)["isError"] != true)
        let cleared = try await waitForWindows(0)
        #expect(cleared.isEmpty)
        _ = try server.finish()
    }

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
                      ["--tools", "wait,lst_apps"],
                      ["--tools", "wait", "--tools", "open_app"], ["--unknown"]] {
            let message = try StdioProcess(flags).finish(status: 2)
            #expect(!message.isEmpty)
        }
    }
}
