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
        if label == "crowded" {
            model.notice = "Review the pending change before continuing."
            model.corrections.add("Use the other draft")
            model.pending = PendingApproval(action: .setValue(id: "e7", value: "Project update"),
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
