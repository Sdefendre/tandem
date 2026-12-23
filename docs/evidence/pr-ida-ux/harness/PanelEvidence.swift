import AppKit
import SwiftUI
@testable import TandemCore

@main
struct PanelEvidence {
    @MainActor static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("usage: render LABEL OUT.png\n".utf8))
            exit(2)
        }
        let label = arguments[1], size = NSSize(width: 560, height: 544)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        let model = AppModel()
        model.isRunning = true
        model.trail = [TrailEntry(kind: .goal, title: "Set the subject to Project update", detail: "In Mail")]
        if label == "approval" {
            model.pending = PendingApproval(action: .setValue(id: "e7", value: "Project update"),
                reason: "Allow changes in Mail (4242) window 1 AXTextField Subject ?", disclosure: nil)
        }
        #if CHOICE
        if label == "crowded" || label == "long" {
            let value = label == "long" ? String(repeating: "Project update ", count: 120) + "END OF VALUE" : "Project update"
            model.notice = "Review the pending change before continuing."
            model.corrections.add("Use the other draft")
            model.pending = PendingApproval(action: .setValue(id: "e7", value: value),
                reason: "Allow changes in Mail (4242) window 1?\nAXTextField Subject\nDraft message",
                disclosure: Policy.changeNotice)
        }
        if label == "choice" {
            model.trail = [TrailEntry(kind: .goal, title: "Press Send", detail: "In Mail")]
            model.choice.present([
                TargetChoice(id: "e3", label: "Send", role: "AXButton", app: "Mail", hint: "x 184, y 210"),
                TargetChoice(id: "e9", label: "Send", role: "AXButton", app: "Mail", hint: "x 184, y 470")
            ])
        }
        #endif
        let host = NSHostingView(rootView: PanelView(model: model).background(Color.black))
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))
        if label == "long" {
            func findScroll(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, let doc = scroll.documentView,
                   doc.frame.height > 400 { return scroll }
                for child in view.subviews {
                    if let scroll = findScroll(child) { return scroll }
                }
                return nil
            }
            guard let scroll = findScroll(host), let doc = scroll.documentView else {
                print("No long scrollable document found")
                exit(1)
            }
            let clip = scroll.contentView
            print("Document height \(doc.frame.height), viewport \(clip.bounds.height)")
            let start = clip.bounds.origin.y
            let end = start < 1 ? doc.frame.height - clip.bounds.height : 0
            clip.scroll(to: NSPoint(x: 0, y: end))
            scroll.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            print("Scroll offset \(start) -> \(clip.bounds.origin.y), expected \(end)")
            guard abs(clip.bounds.origin.y - end) < 1 else { exit(1) }
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width),
                                            pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        bitmap.size = size // one pixel per point, whatever the display scale
        host.cacheDisplay(in: host.bounds, to: bitmap)
        window.orderOut(nil)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        try png.write(to: URL(fileURLWithPath: arguments[2]))
    }
}
