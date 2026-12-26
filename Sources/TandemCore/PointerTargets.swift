import ApplicationServices

/// AX can return a child under the pointer (or a different child on hover).
/// Compare its containing window and nearest wheel consumer, never its label.
@MainActor
struct PointerTargets<Node> {
    let role: (Node) -> String?
    let parent: (Node) -> Node?
    let window: (Node) -> Node?
    let same: (Node, Node) -> Bool

    func belongs(_ node: Node, to expected: Node) -> Bool {
        if let direct = window(node) { return same(direct, expected) }
        // Some AX implementations expose AXParent but omit AXWindow.
        var current = node
        for _ in 0..<32 {
            if same(current, expected) { return true }
            guard role(current) != kAXWindowRole, let next = parent(current) else { return false }
            current = next
        }
        return false
    }

    func region(_ node: Node, in expected: Node) -> Node? {
        guard belongs(node, to: expected) else { return nil }
        return MacExecutor.nearestScrollArea(from: node, role: role, parent: parent) ?? expected
    }

    func matches(_ node: Node, region target: Node, in expected: Node) -> Bool {
        guard let current = region(node, in: expected) else { return false }
        return same(current, target)
    }
}

struct ScrollGeometry {
    let bounds: CGRect
    let targeted: Bool

    init?(visible: CGRect?, pane: (() -> CGRect?)?) {
        guard let visible else { return nil }
        targeted = pane != nil
        if let pane {
            guard let rect = pane() else { return nil }
            bounds = visible.intersection(rect)
        } else {
            bounds = visible
        }
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
    }

    func destination(from start: CGPoint, matches: (CGPoint) -> Bool) -> CGPoint? {
        if bounds.contains(start), !targeted || matches(start) { return start }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        if !targeted || matches(center) { return center }
        // Probe before moving. A nested scroller can cover the center, or
        // the pointer can already be inside the wrong child of the pane.
        for y in [0.15, 0.85, 0.5] {
            for x in [0.15, 0.85, 0.5] where x != 0.5 || y != 0.5 {
                let point = CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
                if matches(point) { return point }
            }
        }
        return nil
    }
}
