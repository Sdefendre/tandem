import Foundation
import Testing
@testable import TandemCore

struct FrameSelectionTests {
    private let blank = [UInt8](repeating: 0, count: 64 * 64)

    @Test func staticAndTinyEditsStayBelowThreshold() {
        var selector = FrameSelector()
        var accepted = [selector.select(blank, at: 1, dirty: false)]
        accepted.append(selector.select(blank, at: 2, dirty: true))
        var edit = blank
        edit[0] = 255
        accepted.append(selector.select(edit, at: 3))
        edit[1] = 255
        accepted.append(selector.select(edit, at: 4))
        edit[2] = 255
        accepted.append(selector.select(edit, at: 5, dirty: false))
        accepted.append(selector.select(edit, at: 6))
        accepted.append(selector.select(blank, at: 7))
        #expect(accepted == [true, false, false, false, true, false, true])
    }

    @Test func thresholdAppliesWithinOneTile() {
        var selector = FrameSelector(threshold: 12)
        let first = selector.select(blank, at: 1)
        var changed = blank
        for row in 56..<64 {
            for col in 56..<64 { changed[row * 64 + col] = 12 }
        }
        let second = selector.select(changed, at: 2)
        #expect(first && second)
    }

    @Test func onlyANewerCaptureCanSatisfyPostActionRefresh() {
        var selector = FrameSelector()
        var accepted = [selector.select(blank, at: 10)]
        let changed = [UInt8](repeating: 255, count: blank.count)
        accepted.append(selector.select(changed, at: 9))
        selector.requireFresh(after: 20)
        accepted.append(selector.select(changed, at: 19))
        accepted.append(selector.select(changed, at: 20))
        accepted.append(selector.select(blank, at: 21, dirty: false))
        accepted.append(selector.select(blank, at: 22))
        #expect(accepted == [true, false, false, false, true, false])
    }

    @Test func longEdgePreservesAspectAndDoesNotUpscale() {
        let landscape = FrameSize(source: CGSize(width: 1920, height: 1080), maxEdge: 448)
        #expect(landscape.width == 448 && landscape.height == 252)
        let portrait = FrameSize(source: CGSize(width: 900, height: 1600), maxEdge: 768)
        #expect(portrait.width == 432 && portrait.height == 768)
        let small = FrameSize(source: CGSize(width: 640, height: 400), maxEdge: 1280)
        #expect(small.width == 640 && small.height == 400)
        let odd = FrameSize(source: CGSize(width: 900, height: 900), maxEdge: 449)
        #expect(odd.width == 448 && odd.height == 448)
    }
}
