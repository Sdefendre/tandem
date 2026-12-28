import Foundation
import Testing
@testable import TandemCore

struct CLIToolListTests {
    @Test func listsEveryPlannerSchemaOnceWithoutAGoal() throws {
        let cli = Process()
        cli.executableURL = try buildProduct("tandem")
        cli.arguments = ["--list-tools"]
        cli.environment = [:]
        let output = Pipe()
        cli.standardOutput = output
        try cli.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        cli.waitUntilExit()
        #expect(cli.terminationStatus == 0)

        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        let expected = try Tool.all.map { tool in
            let function = try #require(tool.schema["function"] as? [String: Any])
            let name = try #require(function["name"] as? String)
            let parameters = try #require(function["parameters"] as? [String: Any])
            let required = try #require(parameters["required"] as? [String])
            return "\(name)(\(required.joined(separator: ", ")))"
        }
        #expect(lines.sorted() == expected.sorted())
        #expect(Set(lines).count == lines.count)
    }

    /// `--max-steps 0` stops valid flags before a run, so no case contacts a provider.
    @Test(arguments: [("wait,lst_apps", true), ("wait,", true), ("", true), ("wait, list_apps", false), ("done", false)])
    func agentRejectsUnknownToolNames(_ tools: String, rejected: Bool) throws {
        let cli = Process()
        cli.executableURL = try buildProduct("tandem")
        cli.arguments = ["--tools", tools, "--max-steps", "0", "Say hello"]
        cli.environment = [:]
        cli.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        cli.standardError = errors
        try cli.run()
        let data = try errors.fileHandleForReading.readToEnd() ?? Data()
        cli.waitUntilExit()
        #expect(cli.terminationStatus == 2)
        #expect(String(decoding: data, as: UTF8.self).contains("Unknown or empty name in --tools") == rejected)
    }
}
