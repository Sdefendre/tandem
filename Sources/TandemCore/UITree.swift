import ApplicationServices
import Foundation

struct UIAttributes: Hashable {
    var role: String
    var title = ""
    var value = ""
    var identifier = ""
    // Local comparison only. Render and transmit only the masked title and value.
    var originalValue: String?
    var originalTitle: String?
    var comparisonValue: String { originalValue ?? value }
    var comparisonTitle: String { originalTitle ?? title }
    var valueKnown = true
    var enabledKnown = true
    var selectedKnown = true
    var focusKnown = true
    var identityKnown = true
    var secure = false
    var focused = false
    var enabled = true
    var selected = false
}

// Share traversal and pruning between real AX elements and small in-memory fixtures.
struct UITree<Node> {
    var elements = [String: Node]()
    var descriptions = [String: UIAttributes]()
    var masked = [UIAttributes]()
    var lines = [String]()
    var incomplete = false
    private var showTruncationMarker = false

    // Keep the marker outside the element IDs and ahead of the planner's text limit.
    var text: String {
        let rows = showTruncationMarker ? ["[UI tree truncated]"] + lines : lines
        return rows.joined(separator: "\n")
    }

    /// `children` returns nil when the read failed. The tree is `incomplete` when anything was left out:
    /// a failed read, children past `childLimit` or `depthLimit`, the node budget, or cancellation.
    /// Local lookups and change checks use the same masked nodes without rendering provider text.
    init(root: Node, depthLimit: Int = 10, countLimit: Int = 160, childLimit: Int = 80,
         renderText: Bool = true, attributes: (Node) -> UIAttributes, children: (Node) -> [Node]?) {
        var truncated = false
        var budget = countLimit
        var visited = 0
        var shown = [(depth: Int, info: UIAttributes, parent: Int)]()
        func visit(_ node: Node, _ depth: Int, _ parent: Int) {
            guard !Task.isCancelled else { incomplete = true; return }
            guard budget > 0 else { truncated = true; return }
            budget -= 1
            visited += 1
            let me = visited
            let info = attributes(node)
            if !info.valueKnown || !info.enabledKnown || !info.selectedKnown || !info.focusKnown || !info.identityKnown {
                incomplete = true
            }
            guard !info.secure else { return }
            // Even unnamed scroll areas need IDs so callers can distinguish adjacent panes.
            let grouping = ["AXGroup", "AXUnknown", "AXSplitGroup"].contains(info.role)
            if !grouping || info.focused || !info.title.isEmpty || !info.value.isEmpty {
                let id = "e\(shown.count + 1)"
                elements[id] = node
                descriptions[id] = info
                shown.append((depth, info, parent))
            }
            guard let nested = children(node) else { incomplete = true; return }
            if nested.isEmpty { return }
            if depth >= depthLimit || nested.count > childLimit { truncated = true }
            guard depth < depthLimit else { return }
            for child in nested.prefix(childLimit) {
                if Task.isCancelled { incomplete = true; break }
                if budget <= 0 { truncated = true; break }
                visit(child, depth + 1, me)
            }
        }
        visit(root, 0, 0)
        if truncated { incomplete = true }
        showTruncationMarker = renderText && truncated
        // Redact before formatting and truncating, including secrets split across sibling elements
        // or across one element's title and value.
        var fragments = [String](), parents = [Int](), owners = [Int](), labels = Set<Int>()
        for (index, entry) in shown.enumerated() {
            if !entry.info.title.isEmpty, !entry.info.value.isEmpty { labels.insert(fragments.count) }
            for field in [entry.info.title, entry.info.value] where !field.isEmpty {
                fragments.append(field)
                parents.append(entry.parent)
                owners.append(index)
            }
        }
        var fields = Array(repeating: [String](), count: shown.count)
        for (offset, found) in SecretRedactor.matches(in: fragments, parents: parents, labels: labels).enumerated() {
            fields[owners[offset]].append(SecretRedactor.mask(fragments[offset], found))
        }
        for (index, entry) in shown.enumerated() {
            var safe = entry.info
            if !safe.title.isEmpty { safe.title = fields[index].first ?? "" }
            if !safe.value.isEmpty { safe.value = fields[index].last ?? "" }
            if safe.value != entry.info.value { safe.originalValue = entry.info.value }
            if safe.title != entry.info.title { safe.originalTitle = entry.info.title }
            masked.append(safe)
            guard renderText else { continue }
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
    let selection: FocusedSelection
}

/// Used only by the repeat guard. UIAttributes also drives target checks and UIDiff.
enum FocusedSelection: Equatable {
    case nonText
    case range(NSRange)
    case unavailable

    static func read<Node>(in tree: UITree<Node>, range: (Node) -> NSRange?) -> Self {
        guard !tree.incomplete else { return .unavailable }
        let focused = tree.descriptions.filter { $0.value.focused }
        guard focused.count == 1, let (id, info) = focused.first,
              let node = tree.elements[id] else { return .unavailable }
        if let selection = range(node) { return .range(selection) }
        // A custom editor can expose a generic role. Only assume no caret for
        // controls with known non-editing roles.
        switch info.role {
        case "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
             "AXMenuItem", "AXSlider", "AXScrollBar", "AXLink", "AXDisclosureTriangle":
            return .nonText
        default: return .unavailable
        }
    }
}

enum AXReader {
    nonisolated static func snapshot(_ window: WindowReference, forInspection: Bool) async -> AXSnapshot {
        let tree = UITree(root: window.element, renderText: forInspection, attributes: attributes, children: treeChildren)
        let selection: FocusedSelection = forInspection ? .unavailable : FocusedSelection.read(in: tree) { node in
            selectedRange(read(node, kAXSelectedTextRangeAttribute))
        }
        return AXSnapshot(tree: tree, selection: selection)
    }

    static func selectedRange(_ value: CFTypeRef?) -> NSRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound,
              range.length >= 0, range.length < NSNotFound - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        readStatus(element, attribute).value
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
        let identityKnown = complete
        let value = readStatus(node, kAXValueAttribute)
        let raw = value.value
        complete = complete && value.ok
        let info = UIAttributes(role: role, title: title.isEmpty ? description : title,
                                value: raw as? String ?? (raw as? NSNumber)?.stringValue ?? "", valueKnown: value.ok, identityKnown: identityKnown)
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
            // A secure field never gives up its text, but its pixels are still in the
            // capture. Black out the whole control rather than only its (unreadable) value.
            guard !read.info.secure else { blackout(node); return }
            let fields = [read.info.title, read.info.value].filter { !$0.isEmpty }
            if !fields.isEmpty {
                let rect = frame(node) ?? .null
                for field in fields {
                    result.boxes.append(.init(text: field, frame: rect, parent: parent, window: window))
                }
                if fields.count == 2 { result.boxes[result.boxes.count - 2].isLabel = true }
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
        if !info.secure {
            let identifier = readStatus(node, kAXIdentifierAttribute)
            info.identifier = identifier.value as? String ?? ""
            info.identityKnown = info.identityKnown && identifier.ok
            let focus = readStatus(node, kAXFocusedAttribute)
            let enabled = readStatus(node, kAXEnabledAttribute)
            let selected = readStatus(node, kAXSelectedAttribute)
            info.focusKnown = focus.ok
            info.enabledKnown = enabled.ok
            info.selectedKnown = selected.ok
            info.focused = focus.value as? Bool ?? false
            info.enabled = enabled.value as? Bool ?? true
            info.selected = selected.value as? Bool ?? false
        }
        return info
    }

    /// Up to 81 children, one past the tree's limit so a longer list shows as cut off. Nil when the read
    /// failed for a reason other than the element having no children.
    static func treeChildren(_ node: AXUIElement) -> [AXUIElement]? {
        // AppKit leaves can return illegalArgument when asked to copy children at index 0.
        // Verify the count first so only confirmed empty lists count as complete.
        var total = 0
        let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &total)
        guard isComplete(status), total >= 0 else { return nil }
        guard total > 0 else { return [] }
        let limit = min(total, 81)
        let nodes = children(node, limit: limit)
        return nodes.count == limit ? nodes : nil
    }

    static func children(_ node: AXUIElement, limit: Int = 80) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, limit, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }
}
