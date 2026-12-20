import AppKit
import SwiftUI

/// One instance per app run or MCP session. Shared here so CLI runs draw the same marks.
@MainActor
package final class AnnotationOverlay: NSObject {
    private(set) var panels = [NSPanel]()
    private var marks = [Annotation]()
    package weak var taskPanel: NSPanel?

    package override init() { super.init() }

    package func clear() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        marks.removeAll()
    }

    func render(_ batch: [Annotation]) -> Bool {
        guard !batch.isEmpty else { clear(); return true }
        let screens = Self.displays()
        guard batch.allSatisfy({ mark in screens.contains { $0.shows(mark) } }) else { return false }
        if marks.isEmpty {
            NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        marks = batch
        redraw(screens)
        return true
    }

    static func displays() -> [AnnotationDisplay] {
        _ = NSApplication.shared
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.map { AnnotationDisplay(frame: $0.frame, primaryMaxY: primary.frame.maxY) }
    }

    @objc private func screensChanged() { redraw(Self.displays()) }

    private func redraw(_ screens: [AnnotationDisplay]) {
        while panels.count > screens.count { panels.removeLast().orderOut(nil) }
        for (index, screen) in screens.enumerated() {
            if index == panels.count {
                let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
                window.isOpaque = false
                window.backgroundColor = .clear
                window.hasShadow = false
                window.ignoresMouseEvents = true
                window.hidesOnDeactivate = false
                // Async CLI/MCP processes don't pump AppKit's window animations. A default
                // transition can leave a scaled panel on screen even after orderOut.
                window.animationBehavior = .none
                window.level = .floating
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                panels.append(window)
            }
            let panel = panels[index]
            panel.contentView = NSHostingView(rootView: AnnotationCanvas(marks: marks, display: screen))
            panel.setFrame(screen.frame, display: true)
            if let taskPanel, taskPanel.isVisible {
                panel.order(.below, relativeTo: taskPanel.windowNumber)
            } else {
                panel.orderFrontRegardless()
            }
        }
    }
}

struct AnnotationCanvas: View {
    let marks: [Annotation]
    let display: AnnotationDisplay

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.clip(to: Path(bounds))
            var captions = [(String, CGPoint)]()
            for mark in marks {
                var path = Path()
                switch mark {
                case .circle(let rect, let text):
                    let box = display.local(rect).insetBy(dx: -7, dy: -7)
                    path.addRoundedRect(in: box, cornerSize: CGSize(width: box.height / 2, height: box.height / 2))
                    if let text, bounds.contains(CGPoint(x: box.midX, y: box.midY)) {
                        captions.append((text, CGPoint(x: box.midX, y: box.minY > 56 ? box.minY - 30 : box.maxY + 30)))
                    }
                case .arrow(let start, let end, let text):
                    let tail = display.local(start), tip = display.local(end)
                    let angle = atan2(tip.y - tail.y, tip.x - tail.x)
                    let length = min(16, hypot(tip.x - tail.x, tip.y - tail.y) * 0.45)
                    path.move(to: tail)
                    path.addLine(to: tip)
                    for offset in [-0.52, 0.52] {
                        path.move(to: tip)
                        path.addLine(to: CGPoint(x: tip.x - length * cos(angle + offset),
                                                 y: tip.y - length * sin(angle + offset)))
                    }
                    if let text, bounds.contains(tail) { captions.append((text, tail)) }
                case .label(let point, let text):
                    if display.shows(mark) { captions.append((text, display.local(point))) }
                    continue
                }
                // A contrasting rim keeps the strokes legible over both dark and light controls.
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                context.stroke(path, with: .color(Color(red: 0.94, green: 0.28, blue: 0.04)),
                               style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            for (caption, anchor) in captions {
                let text = context.resolve(Text(verbatim: caption).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
                let extent = text.measure(in: CGSize(width: min(320, size.width - 48), height: size.height - 40))
                let width = ceil(extent.width) + 28, height = ceil(extent.height) + 18
                let box = CGRect(x: max(8, min(size.width - width - 8, anchor.x - width / 2)),
                                 y: max(8, min(size.height - height - 8, anchor.y - height / 2)),
                                 width: width, height: height)
                let badge = Path(roundedRect: box, cornerRadius: 12)
                context.fill(badge, with: .color(Color(red: 0.10, green: 0.13, blue: 0.19)))
                context.stroke(badge, with: .color(.white), lineWidth: 1.5)
                context.draw(text, in: box.insetBy(dx: 14, dy: 9))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
