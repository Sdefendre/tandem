// Evidence harness, not part of the package. Built by render.sh together with Tandem's app sources.
// It runs the real AgentLoop with a scripted planner and a stand-in executor, feeds the events to a real
// AppModel and renders the real PanelView, next to the tool results the provider would receive.
import AppKit
import SwiftUI
@testable import TandemCore

/// The tool results the provider received. Observed by the view, so the window keeps one view hierarchy
/// for the whole run and the trail keeps its scroll position.
@MainActor @Observable private final class Received {
    var texts = [String]()
}

/// Types "hello", presses Tab, then finishes.
@MainActor private final class ScriptedPlanner: Planner {
    var script: [Action] = [.typeText("hello"), .keyCombo("tab"), .done("Typed hello, then pressed Tab.")]
    let received: Received

    init(received: Received) { self.received = received }

    func next() async throws -> Action {
        // Lay out the previous step before the next one, as in a live run, so the trail scrolls row by row.
        settle(0.3)
        return script.removeFirst()
    }
    func observe(_ result: ActionResult) { received.texts.append(result.text) }
}

/// Stands in for MacExecutor without touching the desktop. Responder.swift supplies each result.
@MainActor private final class HarnessExecutor: Executor {
    let respond = makeResponder()

    func context(for action: Action) -> String { "Form (4242)" }
    func execute(_ action: Action) async throws -> ActionResult { await respond(action) }
}

private struct EvidenceView: View {
    let model: AppModel
    let label: String
    let received: Received

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            PanelView(model: model)
            VStack(alignment: .leading, spacing: 16) {
                Text("\(label): tool results Tandem sent to the provider").font(.title2.bold())
                ForEach(received.texts.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(["type_text \"hello\"", "key_combo tab"][min(index, 1)]).font(.headline)
                        Text(received.texts[index]).font(.system(.body, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .foregroundStyle(.white)
            .frame(width: 620, alignment: .leading)
            .padding(.top, 20)
        }
        .padding(.top, 60)
        .frame(width: 1440, height: 900, alignment: .top)
        .background(Color(red: 0.13, green: 0.15, blue: 0.19))
    }
}

/// Pumps the main run loop so SwiftUI lays out and finishes the trail's scroll animation.
private func settle(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// Scrolls every NSScrollView under the hosting view to its bottom (the trail's latest rows).
@MainActor private func scrollTrailsToBottom(_ view: NSView) {
    if let sv = view as? NSScrollView, let doc = sv.documentView {
        let clip = sv.contentView
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        let y = doc.isFlipped ? maxY : 0
        clip.scroll(to: NSPoint(x: 0, y: y))
        sv.reflectScrolledClipView(clip)
    }
    for sub in view.subviews { scrollTrailsToBottom(sub) }
}

@main
struct PanelEvidence {
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("usage: render LABEL OUT.png\n".utf8))
            exit(2)
        }
        let label = arguments[1], size = NSSize(width: 1440, height: 900)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        let model = AppModel()
        model.notice = "Evidence harness: scripted run with fake window snapshots, no real desktop."
        model.trail = [TrailEntry(kind: .goal, title: "Type hello in Name, then press Tab", detail: "In Form")]
        let received = Received()
        let planner = ScriptedPlanner(received: received)
        let host = NSHostingView(rootView: EvidenceView(model: model, label: label, received: received))
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        settle(0.3)

        _ = await AgentLoop.run(planner: planner, executor: HarnessExecutor(), settings: AgentSettings(),
                                onEvent: { model.record($0) }, confirm: approveAll)
        // Don't replace rootView here: a new hierarchy would rebuild the trail scrolled to the top.
        settle(0.8)
        scrollTrailsToBottom(host)
        settle(0.3)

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
