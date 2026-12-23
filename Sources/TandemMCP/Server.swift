import AppKit
import Darwin
import Logging
import MCP
import Synchronization
import System
import TandemCore

private let cleanupTimeout: TimeInterval = 2

/// A synchronous Accessibility call can strand the CLI on MainActor even after the drain times out.
package final class ShutdownFallback: Sendable {
    private let state = Mutex((armed: false, exit: DispatchWorkItem { Darwin._exit(EXIT_FAILURE) }))

    package init() {}

    package func arm() {
        state.withLock { state in
            guard !state.armed else { return }
            state.armed = true
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + cleanupTimeout + 0.5, execute: state.exit)
        }
    }

    package func cancel() {
        state.withLock { $0.exit.cancel() }
    }
}

/// SDK metadata may contain arbitrary client data, including request IDs and cancellation reasons.
private struct StderrLog: LogHandler {
    var logLevel: Logger.Level = .warning
    var metadata: Logger.Metadata = [:]
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        let message = ToolHost.redact(event.message.description)
        try? FileHandle.standardError.write(contentsOf: Data("tandem.mcp [\(event.level)] \(message)\n".utf8))
    }
}

package struct TandemMCPServer: Sendable {
    private let server: Server
    private let calls: DispatchGroup

    // Describe desktop effects independently of approval. Session bookkeeping (such as
    // retaining inspected elements) doesn't change the app, but visible overlays do.
    private static let annotations: [String: MCP.Tool.Annotations] = [
        "open_folder": .init(title: "Open Folder", readOnlyHint: false, destructiveHint: false,
                             idempotentHint: false, openWorldHint: true),
        "create_note": .init(title: "Create Note", readOnlyHint: false, destructiveHint: false,
                             idempotentHint: false, openWorldHint: true),
        "open_url": .init(title: "Open URL", readOnlyHint: false, destructiveHint: false,
                          idempotentHint: false, openWorldHint: true),
        "list_apps": .init(title: "List Apps", readOnlyHint: true, destructiveHint: false,
                           idempotentHint: true, openWorldHint: true),
        "open_app": .init(title: "Open App", readOnlyHint: false, destructiveHint: false,
                          idempotentHint: false, openWorldHint: true),
        "get_ui_tree": .init(title: "Get UI Tree", readOnlyHint: true, destructiveHint: false,
                             idempotentHint: true, openWorldHint: true),
        "press": .init(title: "Press Element", readOnlyHint: false, destructiveHint: true,
                       idempotentHint: false, openWorldHint: true),
        "set_value": .init(title: "Set Value", readOnlyHint: false, destructiveHint: true,
                           idempotentHint: false, openWorldHint: true),
        "type_text": .init(title: "Type Text", readOnlyHint: false, destructiveHint: true,
                           idempotentHint: false, openWorldHint: true),
        "key_combo": .init(title: "Send Key Combination", readOnlyHint: false, destructiveHint: true,
                           idempotentHint: false, openWorldHint: true),
        "click_at": .init(title: "Click at Position", readOnlyHint: false, destructiveHint: true,
                          idempotentHint: false, openWorldHint: true),
        "highlight": .init(title: "Highlight Element", readOnlyHint: false, destructiveHint: false,
                           idempotentHint: false, openWorldHint: true),
        "annotate": .init(title: "Annotate Screen", readOnlyHint: false, destructiveHint: true,
                          idempotentHint: false, openWorldHint: true),
        "clear_annotations": .init(title: "Clear Annotations", readOnlyHint: false, destructiveHint: true,
                                   idempotentHint: true, openWorldHint: false),
        "scroll": .init(title: "Scroll", readOnlyHint: false, destructiveHint: false,
                        idempotentHint: false, openWorldHint: true),
        "screenshot": .init(title: "Take Screenshot", readOnlyHint: true, destructiveHint: false,
                            idempotentHint: true, openWorldHint: true),
        "run_applescript": .init(title: "Run AppleScript", readOnlyHint: false, destructiveHint: true,
                                 idempotentHint: false, openWorldHint: true),
        "wait": .init(title: "Wait", readOnlyHint: true, destructiveHint: false,
                      idempotentHint: true, openWorldHint: false),
    ]

    private struct MissingAnnotations: LocalizedError {
        let name: String

        var errorDescription: String? { "Missing MCP annotations for \(name)." }
    }

    static func annotations(for name: String) throws -> MCP.Tool.Annotations {
        guard let hints = annotations[name] else { throw MissingAnnotations(name: name) }
        return hints
    }

    static func tools(for settings: Settings) throws -> [MCP.Tool] {
        try ToolHost.specs(for: settings).map { spec in
            let schema = try JSONDecoder().decode(Value.self, from: spec.inputSchema)
            let hints = try annotations(for: spec.name)
            return MCP.Tool(name: spec.name, description: spec.description, inputSchema: schema,
                            annotations: hints)
        }
    }

    /// Unknown, disabled or malformed requests are JSON-RPC errors. Value constraints,
    /// declined reviews and execution failures are tool results with isError set.
    static func call(_ params: CallTool.Parameters, host: ToolHost) async throws -> CallTool.Result {
        let arguments: String
        do {
            arguments = String(decoding: try JSONEncoder().encode(params.arguments ?? [:]), as: UTF8.self)
        } catch {
            throw MCPError.invalidParams(ToolHost.redact(ToolHost.RequestError.invalidArguments.localizedDescription))
        }
        do {
            let output = try await host.call(params.name, arguments: arguments)
            var content: [MCP.Tool.Content] = [.text(output.text)]
            if let image = output.image { content.append(.image(image, mimeType: "image/jpeg")) }
            return CallTool.Result(content: content, isError: output.failed)
        } catch let error as ToolHost.RequestError {
            throw MCPError.invalidParams(ToolHost.redact(error.localizedDescription))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .error(ToolHost.redact(error.localizedDescription))
        }
    }

    static func start(host: ToolHost, transport: any Transport) async throws -> Self {
        let tools = try tools(for: host.settings)
        let server = Server(
            info: Implementation(name: "tandem", version: "0.1.0", title: "Tandem"),
            instructions: "Call one tool at a time. Call get_ui_tree before using element IDs or screenshot. "
                + "The person at the Mac reviews changes, window text and screenshots.",
            capabilities: [.tools], configuration: .strict)
        await server.setHandler(for: ListTools.self) { _, _ in ListTools.Result(tools: tools) }
        let calls = DispatchGroup()
        await server.setHandler(for: CallTool.self) { params, _ in
            calls.enter()
            defer { calls.leave() }
            // A handler scheduled just before stop may only start after the drain.
            try Task.checkCancellation()
            return try await call(params, host: host)
        }
        try await server.start(transport: transport)
        return Self(server: server, calls: calls)
    }

    /// Standard input belongs exclusively to the SDK. Only the native dialog can approve actions.
    @MainActor package static func run(settings: Settings, fallback: ShutdownFallback) async throws {
        let frames = try claimStandardOutput()
        defer { try? frames.close() }
        LoggingSystem.bootstrap { _ in StderrLog() }
        let overlay = AnnotationOverlay()
        defer { overlay.clear() }
        let host = ToolHost(settings: settings, highlight: DesktopFeedback.highlight, overlay: overlay,
                            approve: ApprovalDialog.approve)
        let transport = StdioTransport(output: frames, logger: Logger(label: "tandem.mcp"))
        try Task.checkCancellation()
        let session = try await start(host: host, transport: transport)
        try await session.waitUntilFinished(fallback: fallback)
    }

    /// The SDK cancels handlers on EOF or stop but does not join them. Stop admitting
    /// work first, then wait off the main actor and the Swift cooperative executor.
    func waitUntilFinished(fallback: ShutdownFallback? = nil) async throws {
        var failure: (any Error)?
        do {
            try await withTaskCancellationHandler {
                try await server.waitUntilFinished()
            } onCancel: {
                Task.detached { await server.stop() }
            }
        } catch {
            failure = error
        }
        fallback?.arm()
        await server.stop()
        let drained = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: calls.wait(timeout: .now() + cleanupTimeout) == .success)
            }
        }
        if !drained { throw MCPError.internalError("Timed out waiting for tool cleanup.") }
        if let failure { throw failure }
    }

    /// Hand the SDK a private, close-on-exec duplicate. Even a stray library write to fd 1
    /// now goes to stderr and cannot corrupt the JSON-RPC stream.
    private static func claimStandardOutput() throws -> FileDescriptor {
        let frames = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
        guard frames >= 0 else { throw Errno(rawValue: errno) }
        guard dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
            let error = Errno(rawValue: errno)
            close(frames)
            throw error
        }
        return FileDescriptor(rawValue: frames)
    }
}
