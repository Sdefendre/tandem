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
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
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

    /// Text with global frames for screenshot redaction, with a wider budget than get_ui_tree.
    /// `complete` is false when the traversal stopped early, so some text has no known position.
    nonisolated static func textBoxes(_ window: WindowReference, index: Int) async -> (boxes: [SecretRedactor.TextBox], complete: Bool) {
        var boxes = [SecretRedactor.TextBox]()
        var budget = 1000
        var complete = true
        var visited = 0
        func visit(_ node: AXUIElement, parent: Int, depth: Int) {
            guard budget > 0, depth <= 20, !Task.isCancelled else { complete = false; return }
            budget -= 1
            visited += 1
            let id = visited
            let info = attributes(node)
            guard !info.secure else { return }
            let text = [info.title, info.value].filter { !$0.isEmpty }.joined(separator: " ")
            if !text.isEmpty {
                boxes.append(SecretRedactor.TextBox(text: text, frame: frame(node) ?? .null, parent: parent, window: index))
            }
            var total = 0
            let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &total)
            let kids = children(node, limit: max(budget, 1))
            // A leaf may not support children at all; any other failure leaves the subtree unknown.
            if ![.success, .attributeUnsupported, .noValue].contains(status) || total > kids.count { complete = false }
            for child in kids { visit(child, parent: id, depth: depth + 1) }
        }
        visit(window.element, parent: 0, depth: 0)
        return (boxes, complete)
    }

    static func attributes(_ node: AXUIElement) -> UIAttributes {
        let role = read(node, kAXRoleAttribute) as? String ?? "AXUnknown"
        if read(node, kAXSubroleAttribute) as? String == "AXSecureTextField" || role == "AXSecureTextField" {
            return UIAttributes(role: role, secure: true)
        }
        let title = read(node, kAXTitleAttribute) as? String ?? ""
        let description = read(node, kAXDescriptionAttribute) as? String ?? ""
        let raw = read(node, kAXValueAttribute)
        return UIAttributes(role: role, title: title.isEmpty ? description : title,
                            value: raw as? String ?? (raw as? NSNumber)?.stringValue ?? "",
                            focused: read(node, kAXFocusedAttribute) as? Bool ?? false)
    }

    static func children(_ node: AXUIElement, limit: Int = 80) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, limit, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }
}
