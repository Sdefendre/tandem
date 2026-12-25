import AppKit
import SwiftUI

// AX and CGEvent use a top-left origin. AppKit uses a bottom-left origin
// in the primary screen, while SwiftUI inside each window uses top-left.
@MainActor
final class Callout {
    static let shared = Callout()
    private(set) var panel: NSPanel?
    private var fade: Task<Void, Never>?

    func show(at point: CGPoint, summary: String) {
        hide()
        guard let main = NSScreen.screens.first else { return }
        let global = CGPoint(x: point.x, y: main.frame.maxY - point.y)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(global) }) else { return }
        let frame = screen.frame
        let target = CGPoint(x: global.x - frame.minX, y: frame.maxY - global.y)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = NSHostingView(rootView: Marker(target: target, summary: summary))
        window.setFrame(frame, display: true)
        panel = window
        window.orderFrontRegardless()
        fade = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1200))
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.3
                    window.animator().alphaValue = 0
                }
                self?.hide(ifCurrent: window)
            } catch {}
        }
    }

    func hide(ifCurrent window: NSPanel? = nil) {
        // An AppKit animation can finish after a newer highlight cancels this task.
        if let window, window !== panel { return }
        fade?.cancel()
        fade = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct Marker: View {
    let target: CGPoint
    let summary: String

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let center = CGPoint(
                x: min(width - 125, max(125, target.x + (target.x < width / 2 ? 155 : -155))),
                y: min(height - 50, max(65, target.y + (target.y < 140 ? 84 : -84)))
            )
            Path { path in
                path.move(to: target)
                path.addLine(to: center)
            }
            .stroke(.white, lineWidth: 1.5)
            .shadow(color: .black.opacity(0.7), radius: 1)
            Circle().fill(.black).overlay(Circle().stroke(.white, lineWidth: 2))
                .frame(width: 13, height: 13).shadow(radius: 2).position(target)
            Text(summary)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.black)
                .lineLimit(2)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: 220)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .position(center)
        }.accessibilityHidden(true)
    }
}
