import Darwin
import Foundation

enum ScriptRunner {
    static func run(_ source: String) async throws -> ActionResult {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent() else {
            return ActionResult("Cannot run script.", failed: true)
        }
        let process = Process()
        process.executableURL = directory.appending(path: "TandemScript")
        return try await run(source, using: process)
    }

    static func run(_ source: String, using process: Process, timeout: Duration = .seconds(120)) async throws -> ActionResult {
        guard source.utf8.count <= Tool.maxArgumentBytes else {
            return ActionResult("Cannot run script.", failed: true)
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        process.environment = [:]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            try process.run()
            try Task.checkCancellation()
            try send(source, to: input)
            while process.isRunning {
                if ContinuousClock.now >= deadline {
                    await stop(process, exited: exited)
                    try Task.checkCancellation()
                    return ActionResult("Script timed out. Check the target before retrying.", failed: true)
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            return ActionResult(String(decoding: data, as: UTF8.self), failed: process.terminationStatus != 0)
        } catch {
            await stop(process, exited: exited)
            try Task.checkCancellation()
            return ActionResult("Script helper failed. Run swift build or rebuild the app bundle.", failed: true)
        }
    }

    /// The helper can die before it reads, e.g. if its bundle was replaced. Get an
    /// error from the write instead of a SIGPIPE that would terminate the whole app.
    static func send(_ source: String, to input: Pipe) throws {
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EPIPE) }
        try writer.write(contentsOf: Data(source.utf8))
        try writer.close()
    }

    /// A cancelled task cannot use Task.sleep to wait for termination. Reap
    /// the helper off the cooperative executor, within the server's deadline.
    private static func stop(_ process: Process, exited: DispatchSemaphore) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                defer { done.resume() }
                guard process.isRunning else { return }
                process.terminate()
                if exited.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 0.5)
                }
            }
        }
    }
}
