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
}
