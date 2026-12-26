import AppKit
import ApplicationServices
import AVFoundation
import Speech
import SwiftUI

/// The macOS privacy grants Tandem uses. The app only reads status, asks macOS to prompt,
/// or opens System Settings; it never changes privacy settings itself.
enum Permission: CaseIterable, Identifiable {
    case accessibility, screenRecording, microphone, speech

    enum Status {
        case granted, notRequested, needsAccess, checkSettings, denied, restricted, unavailable

        var canRequest: Bool { self == .notRequested || self == .needsAccess }
        var canOpenSettings: Bool { canRequest || self == .checkSettings || self == .denied }
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        case .microphone: "Microphone"
        case .speech: "Speech Recognition"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: "Control other apps and detect a double press of Escape to stop a task."
        case .screenRecording: "Capture windows for vision. Tandem asks before sending each image."
        case .microphone: "Listen for dictation, spoken corrections and Voice Arrows."
        case .speech: "Turn speech into text. Apple may process audio if on-device recognition is unavailable."
        }
    }

    var settingsURL: URL {
        let pane = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    /// macOS terminates apps that request these without a usage string in Info.plist.
    private var canPrompt: Bool {
        let key = switch self {
        case .microphone: "NSMicrophoneUsageDescription"
        case .speech: "NSSpeechRecognitionUsageDescription"
        case .accessibility, .screenRecording: ""
        }
        guard !key.isEmpty else { return true }
        let description = Bundle.main.object(forInfoDictionaryKey: key) as? String
        return description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var status: Status {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .needsAccess
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .needsAccess
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return canPrompt ? .notRequested : .unavailable
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .unavailable
            }
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return canPrompt ? .notRequested : .unavailable
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .unavailable
            }
        }
    }

    @MainActor fileprivate func request() async {
        switch self {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            guard canPrompt else { return }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speech:
            guard canPrompt else { return }
            await Self.requestSpeechAuthorization()
        }
    }

    /// Nonisolated so the callback, which arrives on a background queue, isn't inferred to be main-actor.
    private nonisolated static func requestSpeechAuthorization() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
        }
    }
}

/// Accessibility and screen capture only report yes/no. After one prompt, a "no"
/// may mean macOS won't prompt again. Keep the settings route across window reopens.
@MainActor @Observable
final class PermissionRequests {
    private var attempted: Set<Permission> = []
    private(set) var pending: Permission?
    private let read: (Permission) -> Permission.Status
    private let prompt: @MainActor (Permission) async -> Void

    init(read: @escaping (Permission) -> Permission.Status = { $0.status },
         prompt: @escaping @MainActor (Permission) async -> Void = { await $0.request() }) {
        self.read = read
        self.prompt = prompt
    }

    func status(for permission: Permission) -> Permission.Status {
        let current = read(permission)
        if current == .needsAccess && attempted.contains(permission) { return .checkSettings }
        return current
    }

    func request(_ permission: Permission) async {
        // Recheck at click time. The user may have changed access since the last refresh.
        guard pending == nil, status(for: permission).canRequest else { return }
        pending = permission
        attempted.insert(permission)
        await prompt(permission)
        pending = nil
    }
}

struct PermissionsView: View {
    let requests: PermissionRequests
    var appURL = Bundle.main.bundleURL
    let openPanel: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            // Read before ForEach. SwiftUI can reuse its rows without invoking the
            // row builder when only the timeline tick has changed.
            let rows = Permission.allCases.map { (permission: $0, status: requests.status(for: $0)) }
            let allowed = rows.allSatisfy { $0.status == .granted }
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(allowed ? "Permissions granted" : "Set up Tandem").font(.title2.bold())
                    Text(allowed ? "You can change access at any time in System Settings."
                         : "Choose which features to enable. You can open apps and do quick calculations without granting access.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 12) {
                    ForEach(rows, id: \.permission) { row in
                        Divider()
                        PermissionRow(permission: row.permission, status: row.status, requests: requests)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text((appURL.path as NSString).abbreviatingWithTildeInPath)
                        .font(.callout.monospaced())
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(appURL.path)
                    if rows.contains(where: { $0.status == .needsAccess || $0.status == .checkSettings }) {
                        Text("If a switch is already on, quit and reopen this copy. After a rebuild, you may need to add this app again in System Settings.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([appURL]) }
                    Spacer()
                    Button("Open Task Panel", action: openPanel)
                        .keyboardShortcut(.defaultAction)
                        .disabled(requests.pending != nil)
                }
            }
        }
        .padding(22)
        .frame(width: 560, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let status: Permission.Status
    let requests: PermissionRequests

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(permission.title).font(.headline)
                    Text(requests.pending == permission ? "Requesting…" : label)
                        .font(.callout.weight(.medium)).foregroundStyle(color)
                }
                Text(permission.purpose)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if status.canOpenSettings {
                VStack(spacing: 6) {
                    if status.canRequest {
                        Button("Request Access") { Task { await requests.request(permission) } }
                            .accessibilityLabel("Request \(permission.title) access")
                    }
                    Button("Open Settings…") { NSWorkspace.shared.open(permission.settingsURL) }
                        .accessibilityLabel("Open \(permission.title) in System Settings")
                }
                .fixedSize()
                .disabled(requests.pending != nil)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
    }

    private var symbol: String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .notRequested, .needsAccess: "circle.dashed"
        case .checkSettings, .restricted, .unavailable: "exclamationmark.triangle.fill"
        case .denied: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch status {
        case .granted: .green
        case .notRequested, .needsAccess, .checkSettings: .orange
        case .denied, .restricted: .red
        case .unavailable: .secondary
        }
    }

    private var label: String {
        switch status {
        case .granted: "Allowed"
        case .notRequested: "Not requested"
        case .needsAccess: "No access"
        case .checkSettings: "Check System Settings"
        case .denied: "Denied"
        case .restricted: "Restricted by macOS"
        case .unavailable: "Unavailable in this build"
        }
    }
}
