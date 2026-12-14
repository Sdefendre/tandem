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

    var endpoint: String? { validatedBaseURL(draft.baseURL) }
    var canSave: Bool { endpoint != nil && !draft.model.trimmingCharacters(in: .whitespaces).isEmpty }

    func refreshKeyState() {
        keyStored = endpoint.flatMap { try? KeychainStore.read(account: $0) }?.isEmpty == false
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
                    TextField("Model", text: $form.draft.model)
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
                    Toggle("Vision: allow screenshots (each one asks first)", isOn: $form.draft.vision)
                    Stepper("Max steps: \(form.draft.maxSteps)", value: $form.draft.maxSteps, in: 1...100)
                    Stepper("Request timeout: \(form.draft.timeoutSeconds) s",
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
                Section("Shortcut") {
                    LabeledContent("Show or hide panel") {
                        HStack {
                            Text(model.isRecordingHotKey ? "Type a shortcut…" : model.hotKey.label).monospaced()
                            Button(model.isRecordingHotKey ? "Cancel" : "Record") {
                                if model.isRecordingHotKey { model.cancelHotKeyRecording() } else { model.recordHotKey() }
                            }
                            Button("Reset") { model.resetHotKey() }.disabled(model.hotKey == HotKeySpec())
                        }
                    }
                    if let error = model.hotKeyError {
                        Text(error).font(.caption).foregroundStyle(.red)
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
        .task(id: form.draft.baseURL) {
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            form.refreshKeyState()
        }
        .onDisappear { model.cancelHotKeyRecording() }
    }
}

/// Normalized base URL (trimmed, no trailing slash), or nil when it is unsafe to send a key to.
func validatedBaseURL(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
          parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
          parts.query == nil, parts.fragment == nil else { return nil }
    return scheme == "https" || (scheme == "http" && isLoopback(text)) ? text : nil
}
