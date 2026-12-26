import AppKit
import SwiftUI
import TandemCore

/// Floating, non-activating panel: typing a goal never deactivates the app the user is working in.
final class FloatingPanel: NSPanel, KeyboardPanel {
    /// Disabled during foreground keystrokes and Voice Arrows.
    var allowsKey = true

    func releaseKeyboard(to pid: pid_t) {
        makeFirstResponder(nil)
        // Ordering out releases the nonactivating panel's WindowServer key focus.
        orderOut(nil)
        orderFrontRegardless()
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid else { return }
        NSApp.yieldActivation(to: app)
        _ = app.activate(options: [])
    }

    init(rootView: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 76),
                   styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        title = "Tandem"
        setAccessibilityLabel("Tandem task panel")
        setAccessibilityHelp("Enter a task for Tandem, review its activity, or stop it.")
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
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

    private var state: String {
        if model.arrowApp != nil { return "Arrows" }
        if model.isListening { return "Listening" }
        if model.isStopping { return "Stopping" }
        if model.choice.active { return "Choose" }
        if model.pending != nil { return "Review" }
        return model.acting ? "Working" : "Thinking"
    }

    private var showsSteering: Bool {
        model.isRunning || (!model.steeringDraft.isEmpty && !model.isListening && model.arrowApp == nil)
    }

    private var height: CGFloat {
        if model.launcher.visible { return 428 }
        if (model.isListening && !model.isCorrecting) || model.arrowApp != nil { return 76 }
        let base: CGFloat = model.pending != nil || model.choice.active ? 544 :
            76 + (model.trail.isEmpty && model.notice == nil ? 0 : 230)
        return base + (showsSteering ? 52 : 0)
    }

    var body: some View {
        Group {
            if model.launcher.visible {
                LauncherView(model: model, launcher: model.launcher)
            } else {
                taskPanel
            }
        }
        .padding(8)
        .frame(width: 560, height: height, alignment: .top)
        .onAppear { fieldFocused = true; model.resizePanel(height: height) }
        .onChange(of: height) { _, value in model.resizePanel(height: value) }
        .onChange(of: model.focusRequest) { fieldFocused = true }
        .onChange(of: model.isListening) { _, active in if !active { fieldFocused = true } }
    }

    private var taskPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Signal(animated: model.isListening || model.isRunning || model.arrowApp != nil)
                if !model.isRunning && !model.isListening && model.arrowApp == nil {
                    Menu {
                        Button("Guide • point and explain") { model.guideOnly = true }
                        Button("Act • perform tasks") { model.guideOnly = false }
                            .disabled(model.settings.liveVision)
                        Divider()
                        Button("Start Voice Arrows") { model.startVoiceArrows() }
                            .disabled(!model.runSettings.permits("key_combo"))
                        Divider()
                        Text(model.settings.model)
                        Text(ProviderEndpoint(model.settings.baseURL)?.base.host ?? "Check provider")
                    } label: {
                        Text(model.guideOnly || model.settings.liveVision ? "Guide" : "Act")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Guide points without changing anything. Act can operate apps.")
                } else {
                    Text(state).font(.system(size: 15, weight: .semibold, design: .rounded))
                }
                if model.isRunning || model.isListening || model.arrowApp != nil {
                    Spacer()
                    if model.isRunning && !model.isListening {
                        Text("Esc twice to stop").font(.caption).foregroundStyle(.secondary)
                        Button { model.toggleListening() } label: {
                            Image(systemName: "mic.fill").font(.title3).frame(width: 28, height: 34)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isStopping)
                        .accessibilityLabel(model.choice.active ? "Speak a number" : "Speak a correction")
                        .help(model.choice.active ? "Say a number or Cancel" : "Speak a correction. It joins the running task at its next step.")
                    }
                    if let app = model.arrowApp {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.arrowFeedback).font(.headline).lineLimit(1)
                            Text("Arrows · " + app + " · Esc to stop")
                                .font(.caption).foregroundStyle(.mint).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else if model.isListening {
                        VStack(alignment: .leading, spacing: 3) {
                            if model.isCorrecting {
                                Text(model.correctionDraft.isEmpty ? (model.listeningChoiceID != nil ? "Say a number…" : "Speak a correction…") : model.correctionDraft)
                                    .lineLimit(1).truncationMode(.head)
                            } else {
                                Text(model.goal.isEmpty ? "Speak your task…" : model.goal)
                                    .lineLimit(1).truncationMode(.head)
                            }
                            Text(model.listeningChoiceID != nil ? "Say a number or Cancel" : model.isCorrecting ? "Joins the task at its next step"
                                 : model.runAfterSpeaking ? "Runs when you pause" : "Review before running")
                                .font(.caption).foregroundStyle(.mint)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { model.toggleListening() } label: {
                            Image(systemName: model.isCorrecting ? "mic.slash" : "keyboard")
                                .font(.title3)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("d", modifiers: .command)
                        .accessibilityLabel(model.listeningChoiceID != nil ? "Stop listening for a number" : model.isCorrecting ? "Cancel correction" : "Switch to typing")
                        .help(model.listeningChoiceID != nil ? "Stop listening and keep the choices open" : model.isCorrecting ? "Discard this correction. The task keeps running." : "Switch to typing (Command-D)")
                        Button { model.submitDictation() } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.mint)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(model.listeningChoiceID != nil ? "Choose this number" : model.isCorrecting ? "Send correction" : "Submit spoken task")
                        .help(model.listeningChoiceID != nil ? "Choose the spoken number" : model.isCorrecting ? "Add these words to the running task" : "Stop dictation and submit this task")
                        .disabled((model.isCorrecting ? model.correctionDraft : model.goal)
                            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if model.showsRevise {
                        Button("Revise") { model.stopAndRevise() }
                            .buttonStyle(.bordered)
                            .fixedSize()
                            .disabled(model.isStopping)
                            .accessibilityLabel("Stop and revise the current request")
                            .help("Stops the current task, then returns its request as an editable draft")
                    }
                    Button {
                        if model.isRunning { model.stop() } else { model.stopListening() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 15, weight: .bold))
                            .frame(width: 98, height: 40)
                            .background(Color(red: 0.82, green: 0.14, blue: 0.19), in: Capsule())
                    }.buttonStyle(.plain).disabled(model.isStopping)
                } else {
                    input
                }
                Button { model.hidePanel() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize Tandem")
            }
            .padding(.leading, 18).padding(.trailing, 11)
            .frame(height: 60)
            .background(Color(red: 0.085, green: 0.095, blue: 0.115), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.14)))
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            if showsSteering { steering }
            if ((!model.isListening && model.arrowApp == nil) || model.isCorrecting) && (!model.trail.isEmpty || model.notice != nil) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(model.trail.last?.kind == .finished ? "Result" : "Activity")
                            .font(.headline)
                        Spacer()
                        if !model.isRunning, model.pending == nil {
                            Button("New task") { model.resetSession() }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Start a new Tandem task")
                        }
                    }
                    if let notice = model.notice {
                        Label(notice, systemImage: "info.circle").font(.callout).lineLimit(2)
                    }
                    if model.choice.active { TargetPromptView(model: model) }
                    if let request = model.pending {
                        ApprovalCard(request: request, model: model)
                    }
                    if !model.corrections.queued.isEmpty || !model.corrections.sending.isEmpty {
                        QueuedCorrections(sending: model.corrections.sending, queued: model.corrections.queued,
                                          discard: model.corrections.discard(id:))
                    }
                    if !model.trail.isEmpty {
                        TrailView(entries: model.trail)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(.primary.opacity(0.12)))
            }
        }
    }

    private var steering: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble").foregroundStyle(.mint)
            if model.isRunning {
                TextField("Steer this task", text: $model.steeringDraft,
                          prompt: Text(model.choice.active ? "Type a number or a correction…" : "Type a correction…")
                            .foregroundColor(.white.opacity(0.72)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onSubmit { model.submitSteering() }
                    .disabled(model.isStopping)
                Button { model.submitSteering() } label: {
                    Label("Send", systemImage: "arrow.up")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14).frame(height: 30)
                        .background(Color.mint, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!model.canSendSteering)
                .help("Send this correction to the running task (Return)")
            } else {
                Text("Unsent").foregroundStyle(.secondary)
                Text(model.steeringDraft).lineLimit(1).textSelection(.enabled)
                Spacer()
                Button("Edit as task") {
                    model.goal = model.steeringDraft
                    model.steeringDraft = ""
                    model.showPanel()
                }
                .disabled(!model.goal.isEmpty)
                Button { model.steeringDraft = "" } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Discard unsent correction")
            }
        }
        .padding(.leading, 18).padding(.trailing, 8)
        .frame(height: 44)
        .background(Color(red: 0.085, green: 0.095, blue: 0.115), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.14)))
        .environment(\.colorScheme, .dark)
    }

    private var input: some View {
        Group {
            Divider().frame(height: 20)
            TextField("Task", text: $model.goal, prompt: Text(model.guideOnly || model.settings.liveVision ? "What should I show you?" : "What should I do?").foregroundColor(.white.opacity(0.72)))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($fieldFocused)
                .onSubmit { model.submit() }
            if !model.guideOnly && !model.settings.liveVision {
                Button { model.toggleLauncher() } label: {
                    Image(systemName: "square.grid.2x2").frame(width: 23, height: 34)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("k", modifiers: .command)
                .accessibilityLabel("Open launcher")
                .help("Apps, routines and clipboard (Command-K)")
            }
            Button { model.showSettings() } label: {
                Image(systemName: "gearshape").frame(width: 23, height: 34)
            }.buttonStyle(.plain).accessibilityLabel("Settings")
            Button { model.toggleListening() } label: {
                Image(systemName: "mic.fill").font(.title3).frame(width: 28, height: 34)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("d", modifiers: .command)
            .accessibilityLabel("Switch to dictation")
            .help(model.runAfterSpeaking ? "Speak a task. It runs when you pause (Command-D)." : "Dictate a draft (Command-D)")
            Button { model.submit() } label: {
                Image(systemName: "arrow.up").font(.title3.bold())
                    .foregroundStyle(.black).frame(width: 38, height: 38)
                    .background(Color.mint, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Run")
            .disabled(model.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

private struct Signal: View {
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !animated || reduceMotion)) { clock in
            HStack(spacing: 2) {
                ForEach(0..<5) { index in
                    let wave = sin(clock.date.timeIntervalSinceReferenceDate * 8 + Double(index) * 1.35)
                    let rest = [8.0, 16, 23, 16, 8]
                    Capsule().fill(Color.mint)
                        .frame(width: 3, height: animated && !reduceMotion ? 15 + 9 * wave : rest[index])
                }
            }.frame(width: 26, height: 28)
        }.accessibilityHidden(true)
    }
}

// MARK: Approval

private struct ApprovalCard: View {
    let request: PendingApproval
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Review: \(request.title)", systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            if let disclosure = request.disclosure {
                // Fixed text, laid out in full whatever the reason below contains.
                Label(disclosure, systemImage: "text.bubble")
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            let reason = Action.reveal(request.reason)
            let arguments = request.arguments
            let lines = reason.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            // Repeat the reason in the scrollable area only if it may exceed the three-line summary.
            let fits = lines.count <= 3 && lines.allSatisfy {
                $0.count <= 100 && (String($0) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width <= 460
            }
            Text(reason).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(fits ? arguments : arguments + "\n\n" + reason)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 76, maxHeight: 160)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let unlocked = ProcessInfo.processInfo.systemUptime >= request.unlocksAt
                HStack {
                    Text(unlocked ? "Confirm with your mouse or trackpad." : "Confirmation unlocks in a moment…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Deny") { model.resolveApproval(false, id: request.id) }
                        .controlSize(.large)
                    HumanOnlyButton(title: request.title, notBefore: request.unlocksAt, enabled: unlocked) {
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

/// Require a fresh mouse event and reject keyboard, AXPress and our own synthetic events.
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

// MARK: Corrections

private struct QueuedCorrections: View {
    let sending: [String]
    let queued: [Corrections.Item]
    let discard: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(queued.isEmpty ? "Sending correction" : "Correction queued for the next step", systemImage: "clock")
                .font(.callout.weight(.medium))
                .foregroundStyle(.mint)
            ForEach(Array(sending.enumerated()), id: \.offset) { _, text in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 0)
                    Text("Sending…").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(queued) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.text).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 0)
                    Button { discard(item.id) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Discard correction: \(item.text)")
                    .help("Discard this correction before the task reaches it")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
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
            .onChange(of: entries.last?.detail) {
                if let last = entries.last, last.kind == .assistant { proxy.scrollTo(last.id, anchor: .bottom) }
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
                        .lineLimit(entry.kind == .finished || entry.kind == .assistant ? nil : 3)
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
        case .assistant, .info: "info.circle"
        case .correction: "text.bubble"
        }
    }

    var color: Color {
        switch self {
        case .goal: .accentColor
        case .call: .secondary
        case .approval: .orange
        case .success, .finished: .green
        case .failure, .stopped: .red
        case .assistant, .info: .secondary
        case .correction: .mint
        }
    }
}
