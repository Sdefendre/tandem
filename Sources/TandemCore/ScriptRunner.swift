import Foundation

enum ScriptRunner {
    static func run(_ source: String) async throws -> ActionResult {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent(),
              source.utf8.count <= 16_384 else {
            return ActionResult("Cannot run script.", failed: true)
        }
        let process = Process()
        process.executableURL = directory.appending(path: "TandemScript")
        process.environment = [:]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do {
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            try input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
            try input.fileHandleForWriting.close()
            while process.isRunning { try await Task.sleep(for: .milliseconds(40)) }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            return ActionResult(String(decoding: data, as: UTF8.self), failed: process.terminationStatus != 0)
        } catch {
            try Task.checkCancellation()
            return ActionResult("Script helper failed. Run swift build or rebuild the app bundle.", failed: true)
        }
    }
}
