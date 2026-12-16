import Foundation

struct FrameSize: Equatable, Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    init(source: CGSize, maxEdge: Int) {
        let scale = min(1, CGFloat(maxEdge) / max(source.width, source.height))
        // Both dimensions must be even for the stream's 4:2:0 chroma plane.
        func pixels(_ length: CGFloat) -> Int {
            let limit = Int(min(length, CGFloat(maxEdge))) / 2
            return max(1, min(limit, Int((length * scale / 2).rounded()))) * 2
        }
        width = pixels(source.width)
        height = pixels(source.height)
    }
}

struct FrameSelector {
    static let side = 64
    private static let tile = 8

    let threshold: Int
    private var lastSeen: UInt64 = 0
    private var keyframe: [UInt8]?

    init(threshold: Int = 8) {
        self.threshold = threshold
    }

    // Use the window server's capture time. A queued callback may predate the action.
    mutating func requireFresh(after time: UInt64) {
        lastSeen = max(lastSeen, time)
        keyframe = nil
    }

    mutating func select(_ luma: [UInt8], at time: UInt64, hint: CGPoint? = nil) -> Bool {
        guard time > lastSeen, luma.count == Self.side * Self.side else { return false }
        lastSeen = time
        if let keyframe {
            guard changed(luma, since: keyframe, hint: hint) else { return false }
        }
        keyframe = luma
        return true
    }

    private func changed(_ grid: [UInt8], since previous: [UInt8], hint: CGPoint?) -> Bool {
        let tile = Self.tile, side = Self.side
        let across = side / tile
        // Prioritize the hinted tile, then wrap around. Dirty rects can omit accumulated edits.
        var first = 0
        if let hint, (0..<1).contains(hint.x), (0..<1).contains(hint.y) {
            first = Int(hint.y * CGFloat(across)) * across + Int(hint.x * CGFloat(across))
        }
        for offset in 0..<(across * across) {
            let index = (first + offset) % (across * across)
            let x = index % across * tile, y = index / across * tile
            var sum = 0
            for row in y..<(y + tile) {
                let start = row * side + x
                for i in start..<(start + tile) {
                    sum += abs(Int(grid[i]) - Int(previous[i]))
                }
            }
            if sum >= threshold * tile * tile { return true }
        }
        return false
    }
}
