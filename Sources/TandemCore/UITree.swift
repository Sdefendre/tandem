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
        func visit(_ node: Node, _ depth: Int) {
            guard budget > 0, depth <= depthLimit, !Task.isCancelled else { return }
            budget -= 1
            let info = attributes(node)
            guard !info.secure else { return }
            let grouping = ["AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea"].contains(info.role)
            if !grouping || info.focused || !info.title.isEmpty || !info.value.isEmpty {
                let id = "e\(lines.count + 1)"
                elements[id] = node
                descriptions[id] = info
                var line = String(repeating: " ", count: depth) + "[\(id)] " + info.role
                if info.focused { line += " focused" }
                for field in [info.title, info.value] where !field.isEmpty {
                    line += " " + String(SecretRedactor.redact(field).prefix(240)).debugDescription
                }
                lines.append(line)
            }
            if depth < depthLimit {
                for child in children(node) {
                    if budget <= 0 { break }
                    visit(child, depth + 1)
                }
            }
        }
        visit(root, 0)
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
        AXSnapshot(tree: UITree(root: window.element, attributes: attributes, children: children))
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
    nonisolated static func textBoxes(_ window: WindowReference) async -> [SecretRedactor.TextBox] {
        var boxes = [SecretRedactor.TextBox]()
        var budget = 600
        func visit(_ node: AXUIElement, parent: Int, depth: Int) {
            guard budget > 0, depth <= 16, !Task.isCancelled else { return }
            budget -= 1
            let id = budget
            let info = attributes(node)
            guard !info.secure else { return }
            let text = [info.title, info.value].filter { !$0.isEmpty }.joined(separator: " ")
            if !text.isEmpty, let frame = frame(node) {
                boxes.append(SecretRedactor.TextBox(text: text, frame: frame, parent: parent))
            }
            for child in children(node) { visit(child, parent: id, depth: depth + 1) }
        }
        visit(window.element, parent: -1, depth: 0)
        return boxes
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

    static func children(_ node: AXUIElement) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 80, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }
}
