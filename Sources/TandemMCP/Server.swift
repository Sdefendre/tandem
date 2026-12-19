import AppKit
import Darwin
import Logging
import MCP
import System
import TandemCore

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

package enum TandemMCPServer {
    static func tools(for settings: Settings) throws -> [MCP.Tool] {
        try ToolHost.specs(for: settings).map { spec in
            let schema = try JSONDecoder().decode(Value.self, from: spec.inputSchema)
            return MCP.Tool(name: spec.name, description: spec.description, inputSchema: schema)
        }
    }

    /// Bad requests are JSON-RPC errors. Declined reviews and execution failures are tool errors.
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

    static func makeServer(host: ToolHost) async throws -> Server {
        let tools = try tools(for: host.settings)
        let server = Server(
            info: Implementation(name: "tandem", version: "0.1.0", title: "Tandem"),
            instructions: "Call one tool at a time. Call get_ui_tree before using element IDs or screenshot. "
                + "The person at the Mac reviews changes, window text and screenshots.",
            capabilities: [.tools], configuration: .strict)
        await server.setHandler(for: ListTools.self) { _, _ in ListTools.Result(tools: tools) }
        await server.setHandler(for: CallTool.self) { params, _ in try await call(params, host: host) }
        return server
    }

    /// Standard input belongs exclusively to the SDK. Only the native dialog can approve actions.
    @MainActor package static func run(settings: Settings) async throws {
        let frames = try claimStandardOutput()
        defer { try? frames.close() }
        LoggingSystem.bootstrap { _ in StderrLog() }
        let host = ToolHost(settings: settings, highlight: DesktopFeedback.highlight, approve: ApprovalDialog.approve)
        let server = try await makeServer(host: host)
        let transport = StdioTransport(output: frames, logger: Logger(label: "tandem.mcp"))
        try await server.start(transport: transport)
        do {
            try await server.waitUntilFinished()
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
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
