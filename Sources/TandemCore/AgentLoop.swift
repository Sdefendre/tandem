import Foundation

@MainActor
enum AgentLoop {
    static func run(planner: Planner, executor: Executor, settings: Settings,
                    onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        let timeout = Duration.seconds(max(1, min(1800, settings.timeoutSeconds)))
        let deadline = ContinuousClock.now + timeout
        let work = Task {
            func check() throws {
                try Task.checkCancellation()
                if ContinuousClock.now >= deadline { throw CancellationError() }
            }
            do {
                for _ in 0..<max(1, min(100, settings.maxSteps)) {
                    try check()
                    let action = try await planner.next()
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
                    // A change report quotes window text, so it follows the get_ui_tree rule: only for a step
                    // the user reviewed, with that tool allowed. The review says so.
                    let sharesText = action.checksChanges && settings.permits("get_ui_tree")
                    var reviewed = false
                    if var reason = Policy.reason(for: action, context: target) {
                        if sharesText { reason += " — its result shares changed window text with the provider." }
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
                        reviewed = true
                    }
                    try check()
                    var result: ActionResult
                    do {
                        result = try await executor.execute(action)
                    } catch {
                        // macOS may already have accepted a side effect before a
                        // focus check or settling delay was interrupted.
                        let cancelled = Task.isCancelled || error is CancellationError
                        onEvent(.result(action.name, status: cancelled ? .interrupted : .failed))
                        throw error
                    }
                    if let change = result.change, !(reviewed && sharesText) {
                        result = ActionResult(change.withheld.summary, failed: result.failed, change: change.withheld)
                    }
                    onEvent(.result(action.name, status: result.failed ? .failed : .ok, change: result.change))
                    try check()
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
