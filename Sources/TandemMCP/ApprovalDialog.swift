import AppKit
import TandemCore

@MainActor
enum ApprovalDialog {
    /// Keep the fixed disclosure outside the scrollable, untrusted window text and arguments.
    static func review(_ action: Action, reason: String) -> String {
        "\(action.reviewText)\n\n\(Action.reveal(reason))"
    }

    static func approve(_ action: Action, _ reason: String, _ disclosure: String?) async -> Bool {
        guard !Task.isCancelled, let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session[kCGSessionLoginDoneKey as String] as? Bool == true else { return false }
        let target = NSWorkspace.shared.frontmostApplication
        if action.requiresForeground && target == nil { return false }
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited, !app.setActivationPolicy(.accessory) { return false }

        let alert = NSAlert()
        alert.window.level = .modalPanel // Keep approval above the floating annotation panels.
        alert.alertStyle = .warning
        alert.messageText = "Allow an MCP client to run \(action.name) on this Mac?"
        alert.informativeText = ["The MCP client will receive the result.", disclosure].compactMap { $0 }.joined(separator: "\n")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 440, height: 230)
        guard let details = scroll.documentView as? NSTextView else { return false }
        details.isEditable = false
        details.isRichText = false
        details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        details.string = review(action, reason: reason)
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Deny").keyEquivalent = "\r"
        alert.addButton(withTitle: action.confirmTitle(control: ReviewTarget.title)).keyEquivalent = ""

        return await runModal {
            app.activate()
            return alert.runModal()
        } abort: { [weak alert] in
            // A delayed cancellation must never dismiss a subsequent review.
            if let alert, NSApp.modalWindow === alert.window { NSApp.abortModal() }
        } restore: {
            // Denial also leaves the review process frontmost. Restore only the reviewed app.
            guard let target, !target.isTerminated, !target.isActive else { return }
            _ = target.activate(options: [])
            for _ in 0..<20 {
                if target.isActive || target.isTerminated || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// runModal pumps a nested event loop. A regular main-queue task can stay
    /// queued until the dialog closes, so wake that loop in its modal mode.
    static func runModal(_ show: () -> NSApplication.ModalResponse,
                         abort: @escaping @MainActor @Sendable () -> Void,
                         restore: @MainActor () async -> Void = {}) async -> Bool {
        let response = await withTaskCancellationHandler {
            guard !Task.isCancelled else { return NSApplication.ModalResponse.abort }
            return show()
        } onCancel: {
            CFRunLoopPerformBlock(CFRunLoopGetMain(), RunLoop.Mode.modalPanel.rawValue as CFString) {
                MainActor.assumeIsolated { abort() }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        if !Task.isCancelled { await restore() }
        return !Task.isCancelled && response == .alertSecondButtonReturn
    }
}

/// The menu-bar app supplies its own callout. The CLI needs a non-activating marker for highlight.
@MainActor
package enum DesktopFeedback {
    static func highlight(_ point: CGPoint, _: String) {
        _ = showMarker(at: point)
    }

    /// A short-lived CLI process must keep the marker visible even when the model finishes immediately.
    package static func showMarker(at point: CGPoint) -> Task<Void, Never>? {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { return nil }
        let rect = NSRect(x: point.x - 16, y: screen.frame.maxY - point.y - 16, width: 32, height: 32)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerRadius = 16
        panel.contentView?.layer?.borderWidth = 4
        panel.contentView?.layer?.borderColor = NSColor.systemOrange.cgColor
        panel.orderFrontRegardless()
        return Task {
            try? await Task.sleep(for: .seconds(1))
            panel.orderOut(nil)
        }
    }
}
