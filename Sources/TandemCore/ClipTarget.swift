import AppKit

/// Capture only the identity of an editable field. Avoid posting keystrokes or modifying
/// the system clipboard. If the app doesn't implement selected text, fail closed.
@MainActor
package struct ClipTarget {
    private let app: NSRunningApplication
    private let window: AXUIElement
    private let field: AXUIElement
    package var name: String { app.localizedName ?? "the front app" }

    package static func containsSecret(_ text: String) -> Bool {
        !SecretRedactor.matches(in: text).isEmpty
    }

    package init?(pid: pid_t) {
        guard AXIsProcessTrusted(), pid != getpid(),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
              let window = AXReader.window(of: pid), let field = Self.editableField(pid) else { return nil }
        self.app = app
        self.window = window
        self.field = field
    }

    private static func editableField(_ pid: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.3)
        var writable = DarwinBoolean(false)
        guard let field = AXReader.element(root, kAXFocusedUIElementAttribute),
              let role = AXReader.read(field, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              AXReader.read(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
        return field
    }

    package func insert(_ text: String) -> Bool {
        let pid = app.processIdentifier
        guard !Task.isCancelled, !app.isTerminated, app.isActive, AXIsProcessTrusted(),
              let current = Self.editableField(pid), CFEqual(field, current),
              let front = AXReader.window(of: pid), CFEqual(window, front), app.isActive else { return false }
        defer { AXLiveCache.shared.invalidate() }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
