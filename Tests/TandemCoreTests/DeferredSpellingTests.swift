import Testing
@testable import TandemCore

struct DeferredSpellingTests {
    @Test func ordinaryWordsStillProtectedAfterUnrelatedOrAmbiguousPhrases() {
        let spelling = NearbySpelling("Katelyn Kaitlyn Shoulder Replies Copied Verified")
        for text in ["summarize the schedule", "kaitlin", "shoulder", "replies", "copied", "verified"] {
            #expect(spelling.correct(text) == text)
        }
    }
}
