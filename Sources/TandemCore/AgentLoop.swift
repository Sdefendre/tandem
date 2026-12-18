import Foundation

@MainActor
enum AgentLoop {
    static func run(planner: Planner, executor: Executor, settings: Settings,
                    onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        await run(prepare: { (planner, executor) }, settings: settings, onEvent: onEvent, confirm: confirm)
    }

    // Resolving a local command may require a cold Accessibility traversal.
    static func run(prepare: @escaping @MainActor () async throws -> (any Planner, any Executor),
                    settings: Settings, onEvent: @escaping Trail,
                    confirm: @escaping Approval) async -> Bool {
        let timeout = Duration.seconds(max(1, min(1800, settings.timeoutSeconds)))
        let deadline = ContinuousClock.now + timeout
        let work = Task {
            func check() throws {
                try Task.checkCancellation()
                if ContinuousClock.now >= deadline { throw CancellationError() }
            }
            do {
                try check()
                let (planner, executor) = try await prepare()
                for _ in 0..<max(1, min(100, settings.maxSteps)) {
                    try check()
                    let action = try await planner.next()
                    try check()
                    onEvent(.call(action))
                    try check()
                    if case .done(let message) = action {
                        onEvent(.finished(message))
                        return true
                    }
                    guard settings.permits(action.name) else {
                        throw AgentError.invalidCall
                    }
                    let target = executor.context(for: action)
                    if let reason = Policy.reason(for: action, context: target) {
                        onEvent(.confirmation(action, reason))
                        let approved = await confirm(action, reason)
                        try check()
                        guard approved else {
                            onEvent(.stopped("Approval declined."))
                            return false
                        }
                        guard !action.requiresForeground || executor.context(for: action) == target else {
                            onEvent(.stopped("Target changed during approval."))
                            return false
                        }
                    }
                    try check()
                    let result: ActionResult
                    do {
                        result = try await executor.execute(action)
                    } catch {
                        // macOS may already have accepted a side effect before a
                        // focus check or settling delay was interrupted.
                        let cancelled = Task.isCancelled || error is CancellationError
                        onEvent(.result(action.name, status: cancelled ? .interrupted : .failed))
                        throw error
                    }
                    onEvent(.result(action.name, status: result.failed ? .failed : .ok))
                    try check()
                    if planner is LocalFastPathPlanner {
                        // A local command has exactly one attempt and no model to recover from failure.
                        if result.failed { onEvent(.stopped(result.text)) }
                        else { onEvent(.finished("Handled locally without a model call.")) }
                        return !result.failed
                    }
                    planner.observe(result)
                }
                throw AgentError.stepLimit
            } catch {
                let message: String
                if ContinuousClock.now >= deadline { message = "Timed out." }
                else if Task.isCancelled || error is CancellationError { message = "Cancelled." }
                else { message = ((error as? AgentError) ?? .network).localizedDescription }
                onEvent(.stopped(message))
                return false
            }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            work.cancel()
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }
}
