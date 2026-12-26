import Observation
import SwiftUI
import TandemCore

/// Editable copy of the settings plus the pending API key. Built fresh each time the window opens.
@MainActor @Observable
final class SettingsForm {
    var draft: AgentSettings
    var apiKey = ""
    private(set) var keyStored = false
    private(set) var status: String?
    @ObservationIgnored private let model: AppModel

    init(model: AppModel) {
        self.model = model
        draft = model.settings
    }

    var endpoint: String? { ProviderEndpoint(draft.baseURL)?.account }
    var canSave: Bool {
        endpoint != nil && !draft.model.trimmingCharacters(in: .whitespaces).isEmpty
            && (!draft.liveVision || (ProviderEndpoint(draft.baseURL)?.isLoopback == true && draft.vision && draft.liveOptions.isValid))
    }

    enum LocalsModel: String {
        case museGlimmer = "locals/muse-glimmer-1.5-30b-int4"
        case lfm3 = "locals/lfm3-1.7b"
    }

    func applyLocalsPreset(_ choice: LocalsModel) {
        draft.baseURL = "http://127.0.0.1:8321/v1"
        draft.model = choice.rawValue
        status = nil
    }

    func refreshKeyState() {
        keyStored = endpoint.flatMap { try? KeychainStore.contains(account: $0) } ?? false
    }

    func save() {
        guard let endpoint else { return }
        if !apiKey.isEmpty {
            do { try KeychainStore.save(apiKey, account: endpoint) } catch {
                status = "Couldn't save the key to the Keychain."
                return
            }
        }
        var updated = draft
        updated.baseURL = endpoint
        updated.model = updated.model.trimmingCharacters(in: .whitespacesAndNewlines)
        model.updateSettings(updated)
        draft = updated
        apiKey = ""
        refreshKeyState()
        status = "Saved."
    }

    func removeKey() {
        guard let endpoint else { return }
        do {
            try KeychainStore.save("", account: endpoint)
            status = "Removed the key for this endpoint."
        } catch {
            status = "Couldn't remove the key from the Keychain."
        }
        refreshKeyState()
    }

    func revert() {
        draft = model.settings
        apiKey = ""
        status = nil
    }
}

struct SettingsView: View {
    let model: AppModel
    @Bindable var form: SettingsForm

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Provider") {
                    TextField("Base URL", text: $form.draft.baseURL)
                    if form.endpoint == nil {
                        Text("Use https://, or http:// only for localhost, with no credentials, query or fragment.")
                            .font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        TextField("Model", text: $form.draft.model)
                        Menu("Locals preset") {
                            Button("Muse Glimmer 1.5") { form.applyLocalsPreset(.museGlimmer) }
                            Button("LFM3-1.7B") { form.applyLocalsPreset(.lfm3) }
                        }
                        .fixedSize()
                        .help("Choose the model running in Locals to fill in Base URL and Model.")
                    }
                    SecureField("API key", text: $form.apiKey,
                                prompt: Text(form.keyStored ? "Saved in Keychain · type to replace" : "Not set for this endpoint"))
                    HStack {
                        Text("Keys live in the Keychain, one per base URL, and are never sent to another endpoint.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove Key", role: .destructive) { form.removeKey() }.disabled(!form.keyStored)
                    }
                }
                Section("Agent") {
                    Toggle("Stream model responses", isOn: $form.draft.streaming)
                    Toggle(isOn: $form.draft.speakReplies) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Speak replies")
                            Text("Read replies aloud and stop automatically when you speak.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Allow screenshots for vision models with approval", isOn: $form.draft.vision)
                        .disabled(form.draft.liveVision)
                    Toggle("Live local window vision", isOn: $form.draft.liveVision)
                    if form.draft.liveVision {
                        Text("Guide mode only. Tandem captures one inspected window and asks before sending each selected image to your local vision model. The default Qwen text model cannot read images.")
                            .font(.caption).foregroundStyle(.secondary)
                        if ProviderEndpoint(form.draft.baseURL)?.isLoopback != true {
                            Text("Choose a loopback provider before saving live vision.")
                                .font(.caption).foregroundStyle(.red)
                        }
                        Text("Each frame uses the screenshot approval prompt.")
                            .font(.caption).foregroundStyle(.secondary)
                        Stepper("Frames per second \(form.draft.liveOptions.fps)", value: $form.draft.liveOptions.fps, in: 1...10)
                        Stepper("Maximum frame edge \(form.draft.liveOptions.maxEdge) px", value: $form.draft.liveOptions.maxEdge, in: 64...4096, step: 64)
                        Stepper("Change threshold \(form.draft.liveOptions.threshold)", value: $form.draft.liveOptions.threshold, in: 1...255)
                        HStack {
                            Text("JPEG quality \(Int((form.draft.liveOptions.jpegQuality * 100).rounded()))%")
                            Slider(value: $form.draft.liveOptions.jpegQuality, in: 0...1, step: 0.05)
                        }
                    }
                    Stepper("Max steps \(form.draft.maxSteps)", value: $form.draft.maxSteps, in: 1...100)
                    Stepper("Run timeout \(form.draft.timeoutSeconds) s",
                            value: $form.draft.timeoutSeconds, in: 10...600, step: 10)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom instructions")
                        TextEditor(text: $form.draft.instructions)
                            .font(.body)
                            .frame(height: 80)
                            .scrollContentBackground(.hidden)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Section("Launcher") {
                    HStack {
                        Text("Apps, routines and clipboard history")
                        Spacer()
                        Button("Manage…") { model.showLauncherSettings() }
                    }
                }
                Section("Shortcut") {
                    HStack {
                        Text("Show or hide panel")
                        Spacer()
                        Text(model.isRecordingHotKey ? "Type a shortcut…" : (model.hotKey?.label ?? "None")).monospaced()
                        Button(model.isRecordingHotKey ? "Cancel" : "Record") {
                            if model.isRecordingHotKey { model.cancelHotKeyRecording() } else { model.recordHotKey() }
                        }
                        Button("Reset") { model.resetHotKey() }
                            .disabled(model.isRecordingHotKey || model.hotKey == HotKeySpec())
                    }
                    .accessibilityElement(children: .contain)
                    if !model.isRecordingHotKey, let error = model.hotKeyError {
                        Text(error).font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Press Esc twice within a second to stop a running task from any app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                if let status = form.status { Text(status).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("Revert") { form.revert() }
                Button("Save") { form.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canSave)
            }
            .padding()
        }
        .frame(width: 540, height: 640)
        // A key typed for one endpoint must not be saved under another.
        .onChange(of: form.draft.baseURL) { form.apiKey = "" }
        .onChange(of: form.draft.liveVision) { _, enabled in
            if enabled { form.draft.vision = true }
        }
        .task(id: form.draft.baseURL) {
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            form.refreshKeyState()
        }
        .onDisappear { model.cancelHotKeyRecording() }
    }
}
