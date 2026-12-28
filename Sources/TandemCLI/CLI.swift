import AppKit
import Darwin
import TandemCore
import TandemMCP

@main
struct CLI {
    static let usage = """
    tandem --permissions
    tandem --list-tools
    tandem mcp [--tools NAME,NAME] [--vision]
    tandem vision-bench [--base-url URL] [--model NAME] [--max-edges 448,768,1280] [--frames 5]
    tandem [--base-url URL] [--model NAME] [--key-env NAME] [--vision | --live-vision] [--no-stream] [--timings]
           [--live-fps 2] [--live-max-edge 768] [--live-threshold 8] [--live-quality 0.75]
           [--max-steps N] [--timeout SECONDS] [--instructions TEXT] [--tools NAME,NAME] "goal"
    Live vision is read-only and loopback-only. Inspect one window and review each image.
    --list-tools prints all planner tools and their required arguments offline.
    Agent runs write JSONL to stdout. Use a terminal for interactive review. No blanket approval.
    mcp (macOS 15+) uses JSON-RPC on stdio and logs to stderr. --tools limits calls and never enables done.
    Include get_ui_tree in --tools for press, set_value, highlight or screenshot.
    Changes, UI trees and screenshots need approval in a Mac dialog. screenshot also needs --vision.
    Tandem masks recognized secrets in text and accessible screenshot regions.
    """

    /// `tandem mcp`: stdout carries JSON-RPC frames only, and approval never reads stdin.
    @MainActor static func serveMCP(_ arguments: ArraySlice<String>) async -> Int32 {
        var args = arguments
        var settings = Settings()
        while let option = args.popFirst() {
            switch option {
            case "--vision": settings.vision = true
            case "--tools":
                guard settings.allowedTools == nil, let value = args.popFirst() else { say(usage); return 2 }
                guard let names = toolNames(value) else { return 2 }
                settings.allowedTools = names
            case "--help": say(usage); return 0
            default: say(usage); return 2
            }
        }
        let fallback = ShutdownFallback()
        // Keep the fallback armed until the CLI itself is back on MainActor.
        defer { fallback.cancel() }
        do {
            guard try !ToolHost.specs(for: settings).isEmpty else { say("No tools enabled."); return 2 }
            let work = Task { try await TandemMCPServer.run(settings: settings, fallback: fallback) }
            let signals = shutdownSignals {
                fallback.arm()
                work.cancel()
            }
            defer { for source in signals { source.cancel() } }
            try await work.value
            return 0
        } catch let error as ToolHost.MissingInspection {
            say("tandem mcp: \(error.localizedDescription)")
            return 2
        } catch {
            say("tandem mcp: \(ToolHost.redact(error.localizedDescription))")
            return 1
        }
    }

    /// A modal review can occupy the main queue. Handle signals off it, and use a
    /// caught disposition so exec restores the helper's default SIGTERM behavior.
    private static func shutdownSignals(_ shutdown: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
        [SIGINT, SIGTERM].map { number in
            signal(number, { _ in })
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler(handler: shutdown)
            source.activate()
            return source
        }
    }

    /// A misspelled name would otherwise silently disable the tool it was meant to allow.
    private static func toolNames(_ value: String) -> Set<String>? {
        let names = Set(value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        guard names.isSubset(of: Tool.all.map(\.name)) else {
            say("Unknown or empty name in --tools. Run tandem --list-tools for the available names.")
            return nil
        }
        return names
    }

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
        case .corrected: log(["event": "correction"])
        case .tookOver: log(["event": "takeover"])
        }
    }

    @MainActor static func approve(_ action: Action, _ reason: String, _ disclosure: String?) async -> Bool {
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else { return false }
        let target = action.requiresForeground ? NSWorkspace.shared.frontmostApplication : nil
        if action.requiresForeground && target == nil { return false }
        // The notice is fixed text on its own line, next to the question, after any untrusted text.
        say("\(Action.reveal(reason))\n\(action.reviewText)\n" + (disclosure.map { "Note: \($0)\n" } ?? "") + "Approve? [y/N]")
        return await response(restoring: target) { $0.lowercased() == "y" } != nil
    }

    @MainActor static func choose(_ items: [TargetChoice]) async -> String? {
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1,
              let target = NSWorkspace.shared.frontmostApplication else { return nil }
        for (index, item) in items.enumerated() {
            let detail = "\(item.label) · \(item.role) · \(item.app) · \(item.hint) · \(item.id)"
            say("\(index + 1). " + Action.reveal(detail).replacingOccurrences(of: "\n", with: " "))
        }
        say("Which one? Enter a number or press Return to cancel.")
        guard let answer = await response(restoring: target, valid: { input in
            items.indices.contains { String($0 + 1) == input }
        }), let number = Int(answer) else { return nil }
        return items[number - 1].id
    }

    // Flush separately for each question. Choosing a control never approves a press.
    @MainActor private static func response(restoring target: NSRunningApplication?,
                                            valid: (String) -> Bool) async -> String? {
        guard tcflush(STDIN_FILENO, TCIFLUSH) == 0 else { return nil }
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while !Task.isCancelled {
            let ready = poll(&input, 1, 0)
            if ready < 0 { return nil }
            if ready > 0 {
                var bytes = [UInt8](repeating: 0, count: 8)
                let count = Darwin.read(STDIN_FILENO, &bytes, 8)
                guard count >= 2, bytes[count - 1] == 10, !Task.isCancelled else { return nil }
                let answer = String(decoding: bytes.prefix(count - 1), as: UTF8.self)
                guard valid(answer) else { return nil }
                // The operator may have brought Terminal forward to answer. Restore
                // the reviewed process only. AgentLoop rechecks it before dispatch.
                if let target, !target.isTerminated, !target.isActive {
                    _ = target.activate(options: [])
                    for _ in 0..<20 {
                        if target.isActive || target.isTerminated || Task.isCancelled { break }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                return Task.isCancelled ? nil : answer
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    @MainActor private final class RunState {
        var marker: Task<Void, Never>?
        var highlighting = false
        var milliseconds: Double?
        var streamed: Bool?
    }

    @MainActor static func main() async {
        var args = CommandLine.arguments.dropFirst()
        if args.first == "--list-tools" {
            guard args.count == 1 else { say(usage); exit(2) }
            for tool in Tool.all {
                print("\(tool.name)(\(tool.requiredArguments.joined(separator: ", ")))")
            }
            return
        }
        if args.first == "--permissions" { Permissions.report(); return }
        if args.first == "mcp" { exit(await serveMCP(args.dropFirst())) }
        let benchmark = args.first == "vision-bench"
        if benchmark { args = args.dropFirst() }
        if args.first == "--help" { print(usage); return }
        var config = Settings()
        var maxEdges = [448, 768, 1280]
        var frames = 5
        if benchmark {
            config.baseURL = "http://127.0.0.1:18652/v1"
            config.model = "local-vlm"
            config.vision = true
            config.liveVision = true
        }
        var key = ""
        var hasLiveOptions = false
        var timings = false
        while let option = args.first, option.hasPrefix("--") {
            args = args.dropFirst()
            if option == "--timings" { timings = true; continue }
            if option == "--no-stream" { config.streaming = false; continue }
            if option == "--vision" { config.vision = true; continue }
            if option == "--live-vision" {
                config.vision = true
                config.liveVision = true
                continue
            }
            if option.hasPrefix("--live-") { hasLiveOptions = true }
            guard let value = args.popFirst() else { say(usage); exit(2) }
            switch option {
            case "--base-url": config.baseURL = value
            case "--model": config.model = value
            case "--live-fps": config.liveOptions.fps = Int(value) ?? 0
            case "--live-max-edge" where !benchmark: config.liveOptions.maxEdge = Int(value) ?? 0
            case "--max-edges" where benchmark:
                maxEdges = value.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
            case "--frames" where benchmark: frames = Int(value) ?? 0
            case "--live-threshold": config.liveOptions.threshold = Int(value) ?? 0
            case "--live-quality": config.liveOptions.jpegQuality = Double(value) ?? -1
            case "--instructions" where !benchmark: config.instructions = value
            case "--tools":
                guard let names = toolNames(value) else { exit(2) }
                config.allowedTools = names
            case "--key-env":
                guard let raw = getenv(value), raw.pointee != 0 else { say("Key variable is unset."); exit(2) }
                key = String(cString: raw)
            case "--max-steps" where !benchmark: config.maxSteps = Int(value) ?? 0
            case "--timeout" where !benchmark: config.timeoutSeconds = Int(value) ?? 0
            default: say(usage); exit(2)
            }
        }
        let goal = args.first ?? ""
        guard benchmark ? args.isEmpty : (args.count == 1 && !goal.isEmpty),
              (1...100).contains(frames), maxEdges.allSatisfy({ (64...4096).contains($0) }),
              (!hasLiveOptions || config.liveVision), config.liveOptions.isValid,
              (1...100).contains(config.maxSteps), (1...1800).contains(config.timeoutSeconds)
        else { say(usage); exit(2) }
        let start = ContinuousClock.now
        let state = RunState()
        // The CLI needs a WindowServer connection before ScreenCaptureKit constructs a window filter.
        if config.liveVision { _ = NSApplication.shared }
        let work = Task {
            if config.liveVision, isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 {
                say("Live vision enabled. Bring the window to inspect to the front within 3 seconds.")
                do { try await Task.sleep(for: .seconds(3)) } catch { return false }
            }
            if benchmark {
                return await VisionBenchmark.run(settings: config, apiKey: key, maxEdges: maxEdges, frames: frames,
                                                  confirm: approve, report: log)
            }
            return await Agent.run(goal: goal, settings: config, providerKey: { [key] in key }, highlight: { point, _ in
                if state.highlighting { state.marker = DesktopFeedback.showMarker(at: point) }
            }, choose: choose, onEvent: { event in
                if case .call(let action) = event { state.highlighting = action.name == "highlight" }
                if case .firstToolDispatch(let elapsed, let streaming) = event {
                    state.milliseconds = milliseconds(elapsed)
                    state.streamed = streaming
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
            log(["event": "timings", "first_tool_dispatch_ms": state.milliseconds as Any,
                 "streamed": state.streamed as Any, "total_wall_ms": milliseconds(start.duration(to: .now))])
        }
        // Let a final highlight finish displaying without including it in agent timings.
        if success { await state.marker?.value }
        exit(success ? 0 : 1)
    }
}
