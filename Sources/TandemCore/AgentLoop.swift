import Foundation

@MainActor
enum AgentLoop {
    static func run(planner: Planner, executor: Executor, settings: Settings,
                    live: LiveSource? = nil, corrections: Corrections? = nil, pointer: PointerContext? = nil,
                    onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        await run(prepare: { (planner, executor) }, settings: settings, live: live, corrections: corrections,
                  pointer: pointer, onEvent: onEvent, confirm: confirm)
    }

    // Resolving a local command may require a cold Accessibility traversal.
    static func run(prepare: @escaping @MainActor () async throws -> (any Planner, any Executor),
                    settings: Settings, live: LiveSource? = nil, corrections: Corrections? = nil, pointer: PointerContext? = nil,
                    onEvent: @escaping Trail, confirm: @escaping Approval) async -> Bool {
        let timeout = Duration.seconds(max(1, min(1800, settings.timeoutSeconds)))
        let deadline = ContinuousClock.now + timeout
        var captureError: AgentError?
        let work = Task {
            func check() throws {
                try Task.checkCancellation()
                if ContinuousClock.now >= deadline { throw CancellationError() }
            }
            do {
                try check()
                let (planner, executor) = try await prepare()
                (executor as? MacExecutor)?.resetLoopGuard()
                if settings.liveVision {
                    _ = try settings.provider()
                    guard live != nil, planner is LivePlanner else { throw AgentError.invalidVision }
                }
                var refresh = false
                var lastActionSucceeded: Bool?
                var evidence = CompletionEvidence()
                var createdNoteTexts = Set<String>()
                var pendingPointer = pointer
                // A correction that asks for an action needs a successful action after it.
                @MainActor func fold() async throws {
                    let requests = planner.executionRequests
                    if let corrections, !corrections.pending.isEmpty {
                        pendingPointer = corrections.fold(into: planner, loopback: ProviderEndpoint(settings.baseURL)?.isLoopback == true)
                    }
                    if planner.executionRequests != requests { lastActionSucceeded = nil }
                    if let pointer = pendingPointer, let chat = planner as? ChatPlanner {
                        pendingPointer = nil
                        try await chat.include(pointer, executor: executor, confirm: confirm)
                        try check()
                        if let live, live.active { try await live.validate() }
                    }
                }
                // A spoken correction can arrive while the model, target picker or review
                // is pending. Close the old tool call before folding the new user turn.
                // Wait is a harmless step boundary. A terminal reply leaves a follow-up draft.
                @MainActor func superseded(_ action: Action) -> Bool {
                    guard planner is ChatPlanner, corrections?.pending.isEmpty == false else { return false }
                    switch action {
                    case .wait, .done: return false
                    default:
                        planner.observe(ActionResult("Action not executed. Replan with the user's correction.", failed: true))
                        if Self.isDesktopAction(action) { lastActionSucceeded = nil }
                        return true
                    }
                }
                for _ in 0..<max(1, min(100, settings.maxSteps)) {
                    try check()
                    var action: Action
                    if let live, live.active, let planner = planner as? LivePlanner {
                        let frame = try await live.reviewedFrame(refresh: refresh, settings: settings, executor: executor,
                                                                 onEvent: onEvent, confirm: confirm)
                        try check()
                        if refresh { planner.observe(ActionResult("Fresh inspected window image attached.")) }
                        refresh = false
                        try await live.validate()
                        try await fold()
                        action = try await planner.next(liveImage: frame?.jpeg)
                        corrections?.applied(onEvent: onEvent)
                        try await live.validate()
                    } else {
                        try await fold()
                        action = try await planner.next()
                        corrections?.applied(onEvent: onEvent)
                    }
                    try check()
                    if superseded(action) { continue }
                    let proposed = action
                    if !(planner is LocalFastPathPlanner), let mac = executor as? MacExecutor,
                       settings.permits(action.name) {
                        action = try await mac.resolvePress(action)
                        try check()
                        if superseded(action) { continue }
                    }
                    onEvent(.call(action))
                    try check()
                    if case .done(let message) = action {
                        guard !planner.requiresObservedAction || lastActionSucceeded == true
                                || planner.allowsCompletionWithoutAction(message) else {
                            onEvent(.stopped(lastActionSucceeded == false
                                ? "The last desktop action failed. Check the target before retrying."
                                : "The requested desktop action was not attempted."))
                            return false
                        }
                        onEvent(.finished(evidence.completion(message)))
                        return true
                    }
                    guard settings.permits(action.name) else {
                        throw AgentError.invalidCall
                    }
                    if settings.liveVision, action == .screenshot {
                        guard live?.active == true else { throw AgentError.windowChanged }
                        refresh = true
                        continue
                    }
                    if case .createNote(let text) = action, createdNoteTexts.contains(text) {
                        let result = ActionResult("A matching temporary note was already created and verified. Do not repeat.")
                        onEvent(.result(action.name, status: .ok))
                        planner.observe(result)
                        continue
                    }
                    let target = executor.context(for: action)
                    // Kept apart from the reason, which quotes untrusted window text and may be cut short.
                    let disclosure = Policy.changeDisclosure(for: action, settings: settings)
                    var reviewed = false
                    if let reason = Policy.reason(for: action, context: target) {
                        onEvent(.confirmation(action, [disclosure, reason].compactMap { $0 }.joined(separator: "\n")))
                        let title = (executor as? MacExecutor)?.reviewTitle(for: action)
                        let approved = await ReviewTarget.$title.withValue(title) {
                            await confirm(action, reason, disclosure)
                        }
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
                    if let live, live.active { try await live.validate() }
                    try check()
                    if superseded(action) {
                        onEvent(.result(action.name, status: .failed))
                        continue
                    }
                    var result: ActionResult
                    do {
                        result = try await executor.execute(action)
                    } catch {
                        // macOS may already have accepted a side effect before a
                        // focus check or settling delay was interrupted.
                        let cancelled = Task.isCancelled || error is CancellationError || error as? AgentError == .takeover
                        onEvent(.result(action.name, status: cancelled ? .interrupted : .failed))
                        throw error
                    }
                    if let change = result.change, !(reviewed && disclosure != nil) {
                        result = ActionResult(change.withheld.summary, failed: result.failed, change: change.withheld)
                    }
                    // The planner recorded its original tool call. Explain any override
                    // in that call's result, after applying the disclosure policy.
                    switch (proposed, action) {
                    case (.press(let original), .press(let selected)) where original != selected,
                         (.setValue(let original, _), .setValue(let selected, _)) where original != selected:
                        let note = "User selected \(selected) instead of \(original) for this \(action.name)."
                        result = ActionResult(note + "\n" + result.text, failed: result.failed, change: result.change)
                    default: break
                    }
                    onEvent(.result(action.name, status: result.failed ? .failed : .ok, change: result.change))
                    if Self.isDesktopAction(action) {
                        lastActionSucceeded = !result.failed
                        evidence.record(result)
                    }
                    if case .createNote(let text) = action, !result.failed { createdNoteTexts.insert(text) }
                    try check()
                    if settings.liveVision, action == .getUITree, let live {
                        guard !result.failed else { throw AgentError.windowChanged }
                        try await live.start()
                    }
                    if let local = planner as? LocalFastPathPlanner {
                        // A local command has exactly one attempt and no model to recover from failure.
                        if result.failed { onEvent(.stopped(result.text)) }
                        else { onEvent(.finished(evidence.completion(local.completion))) }
                        return !result.failed
                    }
                    planner.observe(result)
                }
                throw AgentError.stepLimit
            } catch {
                let message: String
                if let captureError { message = captureError.localizedDescription }
                else if ContinuousClock.now >= deadline { message = "Timed out." }
                else if Task.isCancelled || error is CancellationError { message = "Cancelled." }
                else { message = ((error as? AgentError) ?? .network).localizedDescription }
                if error as? AgentError == .takeover { onEvent(.tookOver) }
                onEvent(.stopped(message))
                return false
            }
        }
        live?.onFailure = { error in
            guard !work.isCancelled, ContinuousClock.now < deadline else { return }
            captureError = error
            work.cancel()
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            work.cancel()
        }
        defer { timer.cancel() }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        await live?.stop()
        live?.onFailure = { _ in }
        return result
    }

    private struct CompletionEvidence {
        private var lastVerifiedChange: String?
        private var finalActionUnverified = false

        // Never copy raw tool output into the completion. Only use a verified
        // app switch or the change report shared with the trail after withholding.
        mutating func record(_ result: ActionResult) {
            guard !result.failed else { finalActionUnverified = true; return }
            if result.switchedApplication {
                lastVerifiedChange = "the requested app came to the front."
                finalActionUnverified = false
            } else if let change = result.change, change.hasChanges {
                lastVerifiedChange = SecretRedactor.redact(change.summary)
                finalActionUnverified = false
            } else {
                finalActionUnverified = true
            }
        }

        func completion(_ message: String) -> String {
            if let lastVerifiedChange {
                let warning = finalActionUnverified ? "\nFinal desktop action: no observed change." : ""
                return "\(message)\nFinished — last verified change: \(lastVerifiedChange)\(warning)"
            }
            guard finalActionUnverified else { return message }
            return "\(message)\nFinished — no observed change: no desktop action produced a verified UI change."
        }
    }

    private static func isDesktopAction(_ action: Action) -> Bool {
        switch action {
        case .openFolder, .createNote, .openURL, .openApp, .press, .setValue, .typeText,
             .keyCombo, .clickAt, .scroll, .runAppleScript:
            true
        case .listApps, .getUITree, .highlight, .annotate, .clearAnnotations, .screenshot, .wait, .done:
            false
        }
    }
}
