import AppKit

package enum VoiceArrow: String {
    case left, right, up, down

    package var symbol: String {
        switch self {
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }

    // Validate the whole utterance before sending even the first arrow.
    package static func parse(_ text: String) -> [Self]? {
        let words = text.lowercased().split { $0.isWhitespace || ",.!?".contains($0) }
        var arrows: [Self] = []
        var needsDirection = true
        for word in words {
            if !needsDirection && (word == "and" || word == "then") {
                needsDirection = true
            } else if let arrow = Self(rawValue: String(word)), arrows.count < 8 {
                arrows.append(arrow)
                needsDirection = false
            } else {
                return nil
            }
        }
        return needsDirection ? nil : arrows
    }
}

@MainActor
package struct ArrowTarget {
    private let app: NSRunningApplication
    private let window: AXUIElement
    package var name: String { app.localizedName ?? "App" }

    package init?() {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular, app.processIdentifier != getpid(),
              let window = Self.focusedWindow(app) else { return nil }
        self.app = app
        self.window = window
    }

    private static func focusedWindow(_ app: NSRunningApplication) -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        return AXReader.element(element, kAXFocusedWindowAttribute)
    }

    package var current: Bool {
        guard !app.isTerminated, AXIsProcessTrusted(), app.isActive,
              let focused = Self.focusedWindow(app) else { return false }
        return CFEqual(window, focused)
    }

    package func send(_ arrow: VoiceArrow) -> Bool {
        guard current, Policy.reason(for: .keyCombo(arrow.rawValue), context: name) == nil,
              let code = Input.codes[arrow.rawValue] else { return false }
        return Input.post(code, to: app.processIdentifier)
    }
}
