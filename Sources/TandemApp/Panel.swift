import AppKit
import SwiftUI
import TandemCore

/// Floating, non-activating panel: typing a goal never deactivates the app the user is working in.
final class FloatingPanel: NSPanel {
    /// Off while a task runs, so the panel can't take keyboard focus away from the target app.
    var allowsKey = true

    init(rootView: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 520),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        contentView = FirstMouseHostingView(rootView: rootView)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Lets Stop and Cancel work on the first click while another app is active.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PanelView: View {
    @Bindable var model: AppModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.isRunning { runningBar } else { inputRow }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.orange)
            }
            if let request = model.pending {
                ApprovalCard(request: request, model: model)
            }
            TrailView(entries: model.trail)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(width: 600, height: 520, alignment: .top)
        .onAppear { fieldFocused = true }
        .onChange(of: model.focusRequest) { fieldFocused = true }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "bicycle").foregroundStyle(.tint)
            Text("Tandem").font(.headline)
            if let name = model.targetName {
                Text("· \(name)").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(model.isRunning ? "Press Esc twice to stop" : "Esc to close")
                .font(.caption).foregroundStyle(.secondary)
            Button { model.showSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .disabled(model.isRunning)
                .help("Settings")
                .accessibilityLabel("Settings")
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("What should Tandem do?", text: $model.goal)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($fieldFocused)
                .onSubmit { model.submit() }
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            Button { model.toggleListening() } label: {
                Image(systemName: model.isListening ? "mic.fill" : "mic")
                    .font(.title3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(model.isListening ? Color.red : Color.secondary)
            .help(model.isListening ? "Stop dictation" : "Dictate")
            .accessibilityLabel(model.isListening ? "Stop dictation" : "Dictate")
            Button("Run") { model.submit() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var runningBar: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isStopping ? "Stopping…" : model.pending == nil ? "Working…" : "Waiting for your review")
                    .font(.headline)
                Text("Esc Esc stops from any app").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { model.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
                    .font(.title3.bold())
                    .frame(minWidth: 120, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(model.isStopping)
        }
        .padding(10)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: Approval

private struct ApprovalCard: View {
    let request: PendingApproval
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Review before Tandem continues", systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(request.reason).font(.callout)
            ScrollView {
                Text(request.action.reviewText)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 70, maxHeight: 160)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let unlocked = ProcessInfo.processInfo.systemUptime >= request.unlocksAt
                HStack {
                    Text(unlocked ? "Click Approve with your mouse or trackpad." : "Approve unlocks in a moment…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.resolveApproval(false, id: request.id) }
                        .controlSize(.large)
                    HumanOnlyButton(title: "Approve", notBefore: request.unlocksAt, enabled: unlocked) {
                        model.resolveApproval(true, id: request.id)
                    }
                    .fixedSize()
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.6)))
    }
}

/// An approve button only a physical click can trigger: no keyboard, no accessibility press,
/// no events posted by this process (the agent), and nothing timestamped before it unlocked.
private struct HumanOnlyButton: NSViewRepresentable {
    let title: String
    let notBefore: TimeInterval
    let enabled: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> HumanClickButton {
        let button = HumanClickButton(frame: .zero)
        button.bezelStyle = .push
        button.controlSize = .large
        button.hasDestructiveAction = true
        button.target = button
        button.action = #selector(HumanClickButton.fire)
        return button
    }

    func updateNSView(_ button: HumanClickButton, context: Context) {
        button.title = title
        button.notBefore = notBefore
        button.isEnabled = enabled
        button.onPress = action
    }
}

private final class HumanClickButton: NSButton {
    var onPress: () -> Void = {}
    var notBefore: TimeInterval = .infinity
    private var tracking = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, event.type == .leftMouseDown, !isAgentSynthetic(event),
              event.timestamp >= notBefore, ProcessInfo.processInfo.systemUptime >= notBefore
        else { return NSSound.beep() }
        tracking = true
        defer { tracking = false }
        super.mouseDown(with: event) // tracks to mouse-up and sends the action only if released inside
    }

    /// Every action path other than a validated mouse-down (keyboard, `performClick`, AXPress) is dropped here.
    @objc func fire() {
        if tracking { onPress() }
    }

    override func accessibilityPerformPress() -> Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension Action {
    /// Every argument in full, with line breaks and invisible characters made visible.
    var reviewText: String {
        let arguments: [(String, String)] = switch self {
        case .listApps, .getUITree, .screenshot: []
        case .openFolder(let path): [("folder", path)]
        case .createNote(let text): [("note", text)]
        case .openURL(let url): [("url", url)]
        case .openApp(let name): [("app", name)]
        case .press(let id): [("element", id)]
        case .setValue(let id, let value): [("element", id), ("value", value)]
        case .typeText(let text): [("text", text)]
        case .keyCombo(let keys): [("keys", keys)]
        case .clickAt(let x, let y): [("x", "\(x)"), ("y", "\(y)")]
        case .runAppleScript(let script): [("script", script)]
        case .wait(let milliseconds): [("milliseconds", "\(milliseconds)")]
        case .done(let summary): [("summary", summary)]
        }
        let body = arguments.map { label, value in
            "\(label) (\(value.count) characters):\n\(Self.reveal(value))"
        }
        return (["action: \(name)"] + body).joined(separator: "\n\n")
    }

    private static func reveal(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": out += "⏎\n"
            case "\r": out += "␍"
            case "\t": out += "⇥"
            default:
                let category = scalar.properties.generalCategory
                if category == .control || category == .format {
                    out += "⟨U+\(String(scalar.value, radix: 16, uppercase: true))⟩"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}

// MARK: Trail

private struct TrailView: View {
    let entries: [TrailEntry]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        TrailRow(entry: entry).id(entry.id)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if entries.isEmpty {
                    Text("Each step Tandem takes will appear here.").foregroundStyle(.secondary)
                }
            }
            .onChange(of: entries.last?.id) { _, last in
                guard let last else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }
}

private struct TrailRow: View {
    let entry: TrailEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.kind.symbol)
                .foregroundStyle(entry.kind.color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.callout.weight(.medium))
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension TrailEntry.Kind {
    var symbol: String {
        switch self {
        case .goal: "target"
        case .call: "arrow.right.circle"
        case .approval: "exclamationmark.shield"
        case .success: "checkmark.circle"
        case .failure: "xmark.circle"
        case .finished: "flag.checkered"
        case .stopped: "stop.circle"
        case .info: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .goal: .accentColor
        case .call: .secondary
        case .approval: .orange
        case .success, .finished: .green
        case .failure, .stopped: .red
        case .info: .secondary
        }
    }
}
