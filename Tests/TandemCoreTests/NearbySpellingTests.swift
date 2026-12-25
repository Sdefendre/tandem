import Testing
@testable import TandemCore

struct NearbySpellingTests {
    @Test func candidatesKeepOriginalSpellingAndBoundaries() {
        let spelling = NearbySpelling("_fetchData _fetchData GitHub PR_01_02 sam@example.com")
        #expect(spelling.correct("fetch data, get hub!") == "_fetchData, GitHub!")
        #expect(spelling.correct("pr_01_02") == "PR_01_02")
        for text in ["pr_0102", "pr_1_02", "samn@example.org"] {
            #expect(spelling.correct(text) == text)
        }
    }

    @Test func exactMatchesStillBlockAmbiguousOrFuzzyReplacements() {
        #expect(NearbySpelling("Forwards ForWards").correct("for wards") == "for wards")
        #expect(NearbySpelling("Forward ForWardd").correct("for ward") == "for ward")
        #expect(NearbySpelling("BuildIndex build_index").correct("build index") == "build index")
    }

    @Test func limitsApplyBeforeDeduplicationAndCorrection() {
        let labels = String(repeating: "Label ", count: 95)
        let inRange = NearbySpelling(labels + "fetchData")
        #expect(inRange.correct("fetch data") == "fetchData")
        #expect(NearbySpelling(labels + "Label fetchData").correct("fetch data") == "fetch data")
        let padded = String(repeating: " ", count: 1990) + "fetch data"
        #expect(inRange.correct(padded).hasSuffix("fetchData"))
        #expect(inRange.correct(padded + "!") == padded + "!")
    }
}
