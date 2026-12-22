import Foundation
import Testing
@testable import TandemCore

struct SpokenRepliesTests {
    @Test func sentencesPreserveLabelsAndOmitFencedCode() async {
        let reply = """
        # **Results**
        - Open [the _report_](https://example.org/report). Is it ready?
        - Run `swift test`   now!
        ```swift
        print("This must stay silent.")
        ```
        Version 3.14 is ready. Next step.
        """
        let parts = await SpokenReplies.sentences(in: reply)
        #expect(parts == ["Results", "Open the report.", "Is it ready?", "Run swift test now!",
                          "Version 3.14 is ready.", "Next step."])
    }

    @Test(arguments: ["", "  \n ", "...?!", "---", "```\nonly code\n```", "~~~swift\nunfinished"])
    func silentContent(_ reply: String) async {
        let parts = await SpokenReplies.sentences(in: reply)
        #expect(parts.isEmpty)
    }

    @Test func legacySettingsKeepTheirValuesWithSpeechOff() throws {
        #expect(!Settings().speakReplies)
        let legacy = Data("""
        {"baseURL":"http://localhost:8000","model":"old","instructions":"brief",
         "maxSteps":5,"timeoutSeconds":60,"vision":true,"stream":false}
        """.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: legacy)
        #expect(!settings.speakReplies)
        #expect(settings.model == "old" && settings.vision && !settings.streaming)
    }
}
