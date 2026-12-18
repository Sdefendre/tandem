import AppKit
import Darwin
import TandemCore

@main
struct CLI {
    static let usage = """
    tandem --permissions
    tandem [--base-url URL] [--model NAME] [--key-env NAME] [--vision] [--no-stream] [--timings]
           [--max-steps N] [--timeout SECONDS] [--instructions TEXT] [--tools NAME,NAME] "goal"
    JSONL on stdout. Use a terminal for interactive review. No blanket approval.
    """

    static func say(_ string: String) {
        FileHandle.standardError.write(Data((string + "\n").utf8))
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    static func log(_ fields: [String: Any]) {
        var event = fields
        event["time"] = ISO8601DateFormatter().string(from: Date())
        guard var data = try? JSONSerialization.data(withJSONObject: event, options: .sortedKeys) else { return }
        data.append(10)
        FileHandle.standardOutput.write(data)
    }

    @MainActor static func record(_ event: AgentEvent) {
        switch event {
        case .firstToolDispatch, .assistantText: break // Keep model output out of JSONL.
        case .call(let action):
            var fields = ["event": "call", "tool": action.name]
            if case .openFolder(let folder) = action,
               ["downloads", "~/downloads", "desktop", "documents", "home"].contains(folder.lowercased()) {
                fields["folder"] = folder.lowercased()
            }
            log(fields)
        case .confirmation(let action, _): log(["event": "confirmation", "tool": action.name])
        case .result(let tool, let status, let change):
            var fields = ["event": "result", "tool": tool, "status": status.rawValue]
            if let change { fields["change"] = change.counts } // counts and kinds only, never window text
            // Public demo evidence can include a small allowlist of observed application IDs.
            let allowed = ["com.apple.TextEdit", "com.apple.finder", "com.apple.calculator", "com.apple.Safari",
                           "com.apple.iCal", "com.apple.mail", "com.apple.systempreferences", "com.apple.Preview"]
            if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, allowed.contains(app) {
                fields["frontmost"] = app
            }
            log(fields)
        case .finished(let message):
            log(["event": "finished"])
            if isatty(STDERR_FILENO) == 1 { say(message.debugDescription) }
        case .stopped(let reason): log(["event": "stopped", "reason": reason])
        }
    }

    @MainActor static func approve(_ action: Action, _ reason: String, _ disclosure: String?) async -> Bool {
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else { return false }
        let target = action.requiresForeground ? NSWorkspace.shared.frontmostApplication : nil
        if action.requiresForeground && target == nil { return false }
        // The notice is fixed text on its own line, next to the question, after any untrusted text.
        say("\(Action.reveal(reason))\n\(action.reviewText)\n" + (disclosure.map { "Note: \($0)\n" } ?? "") + "Approve? [y/N]")
        // Only a response entered after this prompt can approve this specific call.
        guard tcflush(STDIN_FILENO, TCIFLUSH) == 0 else { return false }
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while !Task.isCancelled {
            let ready = poll(&input, 1, 0)
            if ready < 0 { return false }
            if ready > 0 {
                var bytes = [UInt8](repeating: 0, count: 8)
                guard Darwin.read(STDIN_FILENO, &bytes, 8) == 2,
                      String(decoding: bytes.prefix(2), as: UTF8.self).lowercased() == "y\n",
                      !Task.isCancelled else { return false }
                // The operator may have brought Terminal forward to answer. Restore
                // the reviewed process only. AgentLoop rechecks it before dispatch.
                if let target, !target.isTerminated, !target.isActive {
                    _ = target.activate(options: [])
                    for _ in 0..<20 {
                        if target.isActive || target.isTerminated || Task.isCancelled { break }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                return !Task.isCancelled
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @MainActor private final class DispatchTiming {
        var milliseconds: Double?
        var streamed: Bool?
    }

    @MainActor static func main() async {
        var args = CommandLine.arguments.dropFirst()
        if args.first == "--permissions" { Permissions.report(); return }
        if args.first == "--help" { print(usage); return }
        var config = Settings()
        var key = ""
        var timings = false
        while let option = args.first, option.hasPrefix("--") {
            args = args.dropFirst()
            if option == "--timings" { timings = true; continue }
            if option == "--no-stream" { config.streaming = false; continue }
            if option == "--vision" { config.vision = true; continue }
            guard let value = args.popFirst() else { say(usage); exit(2) }
            switch option {
            case "--base-url": config.baseURL = value
            case "--model": config.model = value
            case "--instructions": config.instructions = value
            case "--tools": config.allowedTools = Set(value.split(separator: ",").map(String.init))
            case "--key-env":
                guard let raw = getenv(value), raw.pointee != 0 else { say("Key variable is unset."); exit(2) }
                key = String(cString: raw)
            case "--max-steps": config.maxSteps = Int(value) ?? 0
            case "--timeout": config.timeoutSeconds = Int(value) ?? 0
            default: say(usage); exit(2)
            }
        }
        guard args.count == 1, let goal = args.first, !goal.isEmpty,
              (1...100).contains(config.maxSteps), (1...1800).contains(config.timeoutSeconds)
        else { say(usage); exit(2) }
        let start = ContinuousClock.now
        let dispatch = DispatchTiming()
        let work = Task {
            await Agent.run(goal: goal, settings: config, apiKey: key, onEvent: { event in
                if case .firstToolDispatch(let elapsed, let streaming) = event {
                    dispatch.milliseconds = milliseconds(elapsed)
                    dispatch.streamed = streaming
                }
                record(event)
            }, confirm: approve)
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { work.cancel() }
        interrupt.resume()
        let success = await work.value
        interrupt.cancel()
        if timings {
            log(["event": "timings", "first_tool_dispatch_ms": dispatch.milliseconds as Any,
                 "streamed": dispatch.streamed as Any, "total_wall_ms": milliseconds(start.duration(to: .now))])
        }
        exit(success ? 0 : 1)
    }
}
