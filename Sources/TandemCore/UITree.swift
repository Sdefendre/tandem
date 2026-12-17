import ApplicationServices
import Foundation

struct UIAttributes: Equatable {
    var role: String
    var title = ""
    var value = ""
    var identifier = ""
    var secure = false
    var focused = false
    var enabled = true
    var selected = false
}

// Share traversal and pruning between real AX elements and small in-memory fixtures.
struct UITree<Node> {
    var elements = [String: Node]()
    var descriptions = [String: UIAttributes]()
    var lines = [String]()
    var incomplete = false
    var text: String { lines.joined(separator: "\n") }

    /// `children` returns nil when the read failed. The tree is `incomplete` when anything was left out:
    /// a failed read, children past `childLimit` or `depthLimit`, the node budget, or cancellation.
    init(root: Node, depthLimit: Int = 10, countLimit: Int = 160, childLimit: Int = 80,
         attributes: (Node) -> UIAttributes, children: (Node) -> [Node]?) {
        var budget = countLimit
        func visit(_ node: Node, _ depth: Int) {
            guard !Task.isCancelled, budget > 0 else { incomplete = true; return }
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
                    line += " " + String(field.prefix(240)).debugDescription
                }
                lines.append(line)
            }
            guard let nested = children(node) else { incomplete = true; return }
            if nested.isEmpty { return }
            if depth >= depthLimit || nested.count > childLimit { incomplete = true }
            guard depth < depthLimit else { return }
            for child in nested.prefix(childLimit) {
                if Task.isCancelled || budget <= 0 { incomplete = true; break }
                visit(child, depth + 1)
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

    /// The focused or main window of `pid`, read with the executor's AX messaging timeout.
    static func window(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        return element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
    }

    static func center(_ node: AXUIElement) -> CGPoint? {
        guard let position = read(node, kAXPositionAttribute), let size = read(node, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
    }

    static func attributes(_ node: AXUIElement) -> UIAttributes {
        let role = read(node, kAXRoleAttribute) as? String ?? "AXUnknown"
        if read(node, kAXSubroleAttribute) as? String == "AXSecureTextField" || role == "AXSecureTextField" {
            return UIAttributes(role: role, secure: true)
        }
        let title = read(node, kAXTitleAttribute) as? String ?? ""
        let description = read(node, kAXDescriptionAttribute) as? String ?? ""
        let identifier = read(node, kAXIdentifierAttribute) as? String ?? ""
        let raw = read(node, kAXValueAttribute)
        return UIAttributes(role: role, title: title.isEmpty ? description : title,
                            value: raw as? String ?? (raw as? NSNumber)?.stringValue ?? "",
                            identifier: identifier,
                            focused: read(node, kAXFocusedAttribute) as? Bool ?? false,
                            enabled: read(node, kAXEnabledAttribute) as? Bool ?? true,
                            selected: read(node, kAXSelectedAttribute) as? Bool ?? false)
    }

    /// Up to 81 children, one past the tree's limit so a longer list shows as cut off. Nil when the read
    /// failed for a reason other than the element having no children.
    static func children(_ node: AXUIElement) -> [AXUIElement]? {
        var array: CFArray?
        switch AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 81, &array) {
        case .success: return array as? [AXUIElement] ?? []
        case .noValue, .attributeUnsupported: return []
        default: return nil
        }
    }
}
