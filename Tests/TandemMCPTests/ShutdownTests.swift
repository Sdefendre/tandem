import AppKit
import MCP
import System
import Testing
@testable import TandemCore
@testable import TandemMCP

@MainActor
private final class HelperExecutor: Executor {
    let process = Process()
    var cancelled = false

    func context(for action: Action) -> String { "Test" }

    func execute(_ action: Action) async throws -> ActionResult {
        guard case .runAppleScript(let script) = action else { throw AgentError.invalidCall }
        do {
            return try await ScriptRunner.run(script, using: process)
        } catch is CancellationError {
            cancelled = true
            throw CancellationError()
        }
    }
}

@MainActor
struct ShutdownTests {
    @Test func stalledHelperTimesOutAndIsReaped() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        let result = try await ScriptRunner.run("", using: process, timeout: .milliseconds(80))
        #expect(result.failed)
        #expect(result.text.contains("timed out"))
        #expect(!process.isRunning)
    }

    @Test func eofForcesExitWhenMainActorIsBlocked() async {
        await #expect(processExitsWith: .exitCode(EXIT_FAILURE)) {
            let pair = InMemoryTransport.makePair()
            let host = await ToolHost(settings: Settings(), executor: HelperExecutor()) { _, _, _ in false }
            guard let session = try? await TandemMCPServer.start(host: host, transport: pair.server) else { return }
            await MainActor.run {
                Task.detached {
                    await pair.client.disconnect()
                    try? await session.waitUntilFinished(fallback: ShutdownFallback())
                }
                // Only block the child. Without the fallback it returns normally after four seconds.
                Thread.sleep(forTimeInterval: 4)
            }
        }
    }

    @Test func gracefulShutdownCancelsForcedExit() async {
        await #expect(processExitsWith: .success) {
            let fallback = ShutdownFallback()
            fallback.arm()
            fallback.cancel()
            try await Task.sleep(for: .seconds(3))
        }
    }

    @Test func helperThatClosesItsInputDoesNotKillTheApp() async {
        // Without F_SETNOSIGPIPE, the write terminates this child with SIGPIPE.
        await #expect(processExitsWith: .success) {
            let input = Pipe()
            try input.fileHandleForReading.close()
            #expect(throws: (any Error).self) { try ScriptRunner.send("return 1", to: input) }
        }
    }

    @Test(arguments: [false, true])
    func waitsForHelperExitOnEOFOrCancellation(cancelServer: Bool) async throws {
        let executor = HelperExecutor()
        let helper = executor.process
        helper.executableURL = try buildProduct("TandemScript")
        let host = ToolHost(settings: Settings(), executor: executor) { action, _, _ in
            action == .runAppleScript("delay 30")
        }
        let requests = Pipe(), replies = Pipe()
        func transport(from input: Pipe, to output: Pipe) -> StdioTransport {
            StdioTransport(input: FileDescriptor(rawValue: input.fileHandleForReading.fileDescriptor),
                           output: FileDescriptor(rawValue: output.fileHandleForWriting.fileDescriptor))
        }
        let session = try await TandemMCPServer.start(host: host, transport: transport(from: requests, to: replies))
        let serving = Task { try await session.waitUntilFinished() }
        let client = Client(name: "ShutdownTests", version: "1")
        defer {
            serving.cancel()
            if helper.isRunning { kill(helper.processIdentifier, SIGKILL) }
        }
        _ = try await client.connect(transport: transport(from: replies, to: requests))
        let call = Task { try await client.callTool(name: "run_applescript", arguments: ["script": "delay 30"]) }
        let deadline = ContinuousClock.now + .seconds(4)
        while !helper.isRunning, !executor.cancelled, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(helper.isRunning)
        // Exercise shutdown even when the helper is suspended mid-script.
        try #require(helper.suspend())
        await client.disconnect()
        if cancelServer {
            serving.cancel()
        } else {
            try requests.fileHandleForWriting.close()
        }
        try await serving.value
        #expect(executor.cancelled)
        #expect(!helper.isRunning)
        _ = await call.result
    }

    @Test func denyingReviewRestoresFocusWithoutApproving() async {
        var restored = false
        let approved = await ApprovalDialog.runModal {
            .alertFirstButtonReturn
        } abort: {
            Issue.record("Unexpected cancellation")
        } restore: {
            restored = true
        }
        #expect(restored)
        #expect(!approved)
    }

    @Test func cancellationWakesTheModalLoopAndDeniesALateApprove() async {
        // Exercise the same nested run-loop mode without showing or clicking a real dialog.
        let mode = RunLoop.Mode.modalPanel.rawValue as CFString
        let (readiness, worker) = AsyncStream<Void>.makeStream()
        let entered = DispatchSemaphore(value: 0)
        defer { entered.signal() } // Release the worker even if the dialog never opens.
        var aborted = false
        let pending = Task {
            // Keep worker startup outside the modal loop's two-second deadline.
            var ready = readiness.makeAsyncIterator()
            _ = await ready.next()
            return await ApprovalDialog.runModal {
                CFRunLoopPerformBlock(CFRunLoopGetMain(), mode) { entered.signal() }
                let timer = Timer(fire: .distantFuture, interval: 0, repeats: false) { _ in }
                RunLoop.main.add(timer, forMode: .modalPanel)
                defer { timer.invalidate() }
                let result = CFRunLoopRunInMode(CFRunLoopMode(rawValue: mode), 2, false)
                #expect(result == .stopped)
                return .alertSecondButtonReturn
            } abort: {
                aborted = true
                CFRunLoopStop(CFRunLoopGetMain())
            }
        }
        Thread.detachNewThread {
            worker.yield()
            worker.finish()
            entered.wait()
            pending.cancel()
        }
        let approved = await pending.value
        #expect(aborted)
        #expect(!approved)
    }
}
