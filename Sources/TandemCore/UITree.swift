import ApplicationServices
import Foundation

struct UIAttributes: Equatable {
    var role: String
    var title = ""
    var value = ""
    var secure = false
    var focused = false
}

// Share traversal and pruning between real AX elements and small in-memory fixtures.
struct UITree<Node> {
    var elements = [String: Node]()
    var descriptions = [String: UIAttributes]()
    var lines = [String]()
    var text: String { lines.joined(separator: "\n") }

    init(root: Node, depthLimit: Int = 10, countLimit: Int = 160,
         attributes: (Node) -> UIAttributes, children: (Node) -> [Node]) {
        var budget = countLimit
        var visited = 0
        var shown = [(depth: Int, info: UIAttributes, parent: Int)]()
        func visit(_ node: Node, _ depth: Int, _ parent: Int) {
            guard budget > 0, depth <= depthLimit, !Task.isCancelled else { return }
            budget -= 1
            visited += 1
            let me = visited
            let info = attributes(node)
            guard !info.secure else { return }
            let grouping = ["AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea"].contains(info.role)
            if !grouping || info.focused || !info.title.isEmpty || !info.value.isEmpty {
                let id = "e\(shown.count + 1)"
                elements[id] = node
                descriptions[id] = info
                shown.append((depth, info, parent))
            }
            if depth < depthLimit {
                for child in children(node) {
                    if budget <= 0 { break }
                    visit(child, depth + 1, me)
                }
            }
        }
        visit(root, 0, 0)
        // Redact before formatting and truncating, including secrets split across sibling elements
        // or across one element's title and value.
        var fragments = [String](), parents = [Int](), owners = [Int]()
        for (index, entry) in shown.enumerated() {
            for field in [entry.info.title, entry.info.value] where !field.isEmpty {
                fragments.append(field)
                parents.append(entry.parent)
                owners.append(index)
            }
        }
        var fields = Array(repeating: [String](), count: shown.count)
        for (offset, found) in SecretRedactor.matches(in: fragments, parents: parents).enumerated() {
            fields[owners[offset]].append(SecretRedactor.mask(fragments[offset], found))
        }
        for (index, entry) in shown.enumerated() {
            var line = String(repeating: " ", count: entry.depth) + "[e\(index + 1)] " + entry.info.role
            if entry.info.focused { line += " focused" }
            for field in fields[index] { line += " " + String(field.prefix(240)).debugDescription }
            lines.append(line)
        }
    }
}

// AX objects are immutable references. A traversal owns its references
// exclusively until it returns a completed snapshot to the main actor.
struct WindowReference: @unchecked Sendable {
    let element: AXUIElement
}

struct AXSnapshot: @unchecked Sendable {
    let tree: UITree<AXUIElement>
}

enum AXReader {
    nonisolated static func snapshot(_ window: WindowReference) async -> AXSnapshot {
        AXSnapshot(tree: UITree(root: window.element, attributes: attributes, children: { children($0) }))
    }

    static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        readStatus(element, attribute).value
    }

    static func element(_ root: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let object = read(root, attribute), CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    static func frame(_ node: AXUIElement) -> CGRect? {
        guard let position = read(node, kAXPositionAttribute), let size = read(node, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func center(_ node: AXUIElement) -> CGPoint? {
        frame(node).map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// Result of reading Accessibility text and bounds from one window for screenshot redaction.
    struct ScreenText: Sendable {
        var boxes = [SecretRedactor.TextBox]()
        var fallbackFrames = [CGRect]()
        var refused = false
    }

    static func isComplete(_ error: AXError) -> Bool {
        [.success, .attributeUnsupported, .noValue].contains(error)
    }

    static func readStatus(_ element: AXUIElement, _ attribute: String) -> (value: CFTypeRef?, ok: Bool) {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (status == .success ? value : nil, isComplete(status))
    }

    private static func attributesStatus(_ node: AXUIElement) -> (info: UIAttributes, ok: Bool) {
        var complete = true
        func attribute(_ name: String) -> CFTypeRef? {
            let result = readStatus(node, name)
            if !result.ok { complete = false }
            return result.value
        }
        let role = attribute(kAXRoleAttribute) as? String ?? "AXUnknown"
        if attribute(kAXSubroleAttribute) as? String == "AXSecureTextField" || role == "AXSecureTextField" {
            return (UIAttributes(role: role, secure: true), complete)
        }
        let title = attribute(kAXTitleAttribute) as? String ?? ""
        let description = attribute(kAXDescriptionAttribute) as? String ?? ""
        let raw = attribute(kAXValueAttribute)
        let info = UIAttributes(role: role, title: title.isEmpty ? description : title,
                                value: raw as? String ?? (raw as? NSNumber)?.stringValue ?? "")
        return (info, complete)
    }

    private static func childrenStatus(_ node: AXUIElement, limit: Int) -> (children: [AXUIElement], complete: Bool) {
        var total = 0
        let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &total)
        guard isComplete(status), total <= limit else { return ([], false) }
        guard total > 0 else { return ([], true) }
        let kids = children(node, limit: total)
        return (kids, kids.count == total)
    }

    /// One box per nonempty field. Unreadable subtrees need a known frame for blackout.
    static func collectTextBoxes<Node>(
        root: Node,
        window: Int,
        budgetLimit: Int = 1000,
        depthLimit: Int = 20,
        attributes: (Node) -> (info: UIAttributes, ok: Bool),
        frame: (Node) -> CGRect?,
        children: (Node, Int) -> (children: [Node], complete: Bool)
    ) -> ScreenText {
        var result = ScreenText()
        var visited = 0
        func blackout(_ node: Node) {
            if let rect = frame(node) { result.fallbackFrames.append(rect) }
            else { result.refused = true }
        }

        func visit(_ node: Node, parent: Int, depth: Int, limit: Int) {
            if Task.isCancelled { result.refused = true; return }
            guard visited < limit else { blackout(node); return }
            visited += 1
            let id = visited
            let read = attributes(node)
            guard read.ok else { blackout(node); return }
            guard !read.info.secure else { return }
            let fields = [read.info.title, read.info.value].filter { !$0.isEmpty }
            if !fields.isEmpty {
                let rect = frame(node) ?? .null
                for field in fields {
                    result.boxes.append(.init(text: field, frame: rect, parent: parent, window: window))
                }
            }
            let remaining = depth < depthLimit ? limit - visited : 0
            let kids = children(node, remaining)
            guard kids.complete, kids.children.count <= remaining else { blackout(node); return }
            // Reserve one visit for each remaining sibling. A large web view shouldn't
            // exhaust the budget for its window's other controls.
            for (offset, child) in kids.children.enumerated() {
                let reserved = kids.children.count - offset - 1
                visit(child, parent: id, depth: depth + 1, limit: limit - reserved)
                if result.refused { return }
            }
        }
        visit(root, parent: 0, depth: 0, limit: budgetLimit)
        return result
    }

    nonisolated static func textBoxes(_ window: WindowReference, index: Int) async -> ScreenText {
        collectTextBoxes(root: window.element, window: index,
                         attributes: attributesStatus, frame: frame, children: childrenStatus)
    }

    static func attributes(_ node: AXUIElement) -> UIAttributes {
        var info = attributesStatus(node).info
        if !info.secure { info.focused = read(node, kAXFocusedAttribute) as? Bool ?? false }
        return info
    }

    static func children(_ node: AXUIElement, limit: Int = 80) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, limit, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }
}
