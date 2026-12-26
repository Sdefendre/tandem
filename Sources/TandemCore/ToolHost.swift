import Foundation

/// A single desktop session for an external client, independent of the model and agent loop.
@MainActor
package final class ToolHost {
    package struct Spec: Sendable {
        package let name: String
        package let description: String
        package let inputSchema: Data
    }

    package struct Output: Sendable {
        package let text: String
        package let image: Data?
        package let failed: Bool

        fileprivate init(_ text: String, screenshot: SecretRedactor.Screenshot? = nil, failed: Bool = false) {
            self.text = SecretRedactor.redact(text)
            self.image = screenshot?.jpeg
            self.failed = failed
        }
    }

    /// Never echo an unknown name or any arguments back to the client.
    package enum RequestError: Error, LocalizedError {
        case unknownTool, notAllowed, invalidArguments

        package var errorDescription: String? {
            switch self {
            case .unknownTool: "Unknown tool."
            case .notAllowed: "Tool not enabled for this server."
            case .invalidArguments: "Invalid tool arguments."
            }
        }
    }

    package nonisolated let settings: Settings
    private let executor: any Executor
    private let approve: Approval
    private var busy = false

    package struct MissingInspection: LocalizedError {
        let tools: [String]
        package var errorDescription: String? {
            "Include get_ui_tree in --tools to use \(tools.joined(separator: ", "))."
        }
    }

    /// Use the same schemas the planner advertises. A broken schema must never silently
    /// become a tool accepting arbitrary arguments.
    package nonisolated static func specs(for settings: Settings) throws -> [Spec] {
        if let requested = settings.allowedTools, !requested.contains("get_ui_tree") {
            let dependent = ["press", "set_value", "highlight", "screenshot", "click_at"].filter(requested.contains)
            guard dependent.isEmpty else { throw MissingInspection(tools: dependent) }
        }
        return try Tool.all.filter { $0.name != "done" && settings.permits($0.name) }.map { tool in
            guard let function = tool.schema["function"] as? [String: Any],
                  let parameters = function["parameters"] else { throw AgentError.invalidCall }
            let data = try JSONSerialization.data(withJSONObject: parameters)
            return Spec(name: tool.name, description: tool.description, inputSchema: data)
        }
    }

    package nonisolated static func redact(_ text: String) -> String { SecretRedactor.redact(text) }

    package init(settings: Settings, executor: any Executor, approve: @escaping Approval) {
        self.settings = settings
        self.executor = executor
        self.approve = approve
    }

    package convenience init(settings: Settings, highlight: @escaping @MainActor (CGPoint, String) -> Void,
                             overlay: AnnotationOverlay, approve: @escaping Approval) {
        let executor = MacExecutor()
        executor.highlight = highlight
        executor.renderAnnotations = overlay.render
        self.init(settings: settings, executor: executor, approve: approve)
    }

    /// Validate before asking the person at the Mac to review the exact action to be executed.
    package func call(_ name: String, arguments: String) async throws -> Output {
        guard name != "done", Tool.all.contains(where: { $0.name == name }) else { throw RequestError.unknownTool }
        guard settings.permits(name) else { throw RequestError.notAllowed }
        let action: Action
        do {
            action = try Tool.validatedAction(name: name, arguments: arguments)
        } catch let error as Tool.InvalidValue {
            return Output(error.message, failed: true)
        } catch {
            throw RequestError.invalidArguments
        }

        // MCP handlers can overlap across awaits. Never replace the inspected elements or
        // the approved window while another request is being reviewed or dispatched.
        try Task.checkCancellation()
        guard !busy else { return Output("Another tool call is in progress.", failed: true) }
        busy = true
        defer { busy = false }

        let target = executor.context(for: action)
        if let problem = (executor as? MacExecutor)?.inspectionFailure(for: action) {
            return Output(problem.text, failed: true)
        }
        let disclosure = Policy.changeDisclosure(for: action, settings: settings)
        if action.requiresApproval {
            let reason = switch action {
            case .getUITree: "Share accessible window text from \(target) with the MCP client?"
            case .screenshot: "Share this app’s windows on the main display with the MCP client?\n\(target)"
            case .clickAt: "Click a screen position with an unknown target?\n\(target)"
            default: Policy.reason(for: action, context: target)
                ?? (action.requiresForeground ? "Allow this action in \(target)?" : "Allow this action on this Mac?")
            }
            let title = (executor as? MacExecutor)?.reviewTitle(for: action)
            let approved = await ReviewTarget.$title.withValue(title) {
                await approve(action, reason, disclosure)
            }
            try Task.checkCancellation()
            guard approved else { return Output(AgentError.declined.localizedDescription, failed: true) }
            guard !action.requiresForeground || executor.context(for: action) == target else {
                return Output("Target changed during approval.", failed: true)
            }
        }

        try Task.checkCancellation()
        let result = try await executor.execute(action)
        try Task.checkCancellation()
        if let change = result.change, !action.requiresApproval || disclosure == nil {
            return Output(change.withheld.summary, failed: result.failed)
        }
        if action == .screenshot && !result.failed {
            guard let screenshot = result.screenshot else {
                return Output("Redacted screenshot unavailable.", failed: true)
            }
            return Output(result.text, screenshot: screenshot)
        }
        return Output(result.text, failed: result.failed)
    }
}
