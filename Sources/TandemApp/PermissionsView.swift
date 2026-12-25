import AppKit
import ApplicationServices
import AVFoundation
import Speech
import SwiftUI

/// The macOS privacy grants Tandem uses. The app only reads status, asks macOS to prompt,
/// or opens System Settings; it never changes privacy settings itself.
enum Permission: CaseIterable, Identifiable {
    case accessibility, screenRecording, microphone, speech

    enum Status { case granted, notRequested, denied, unavailable }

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
        case .accessibility: "Read and operate controls in other apps and detect two Escape presses to stop a task."
        case .screenRecording: "Live Vision captures locally before review. Tandem asks before sending each image."
        case .microphone: "Only for dictating a goal."
        case .speech: "Only for dictation. Turns your speech into text."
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
        return key.isEmpty || Bundle.main.object(forInfoDictionaryKey: key) != nil
    }

    var status: Status {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notRequested
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notRequested
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return canPrompt ? .notRequested : .unavailable
            default: return .denied
            }
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return canPrompt ? .notRequested : .unavailable
            default: return .denied
            }
        }
    }

    @MainActor func request() async {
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

struct PermissionsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Tandem").font(.title2.bold())
                Text("Tandem works inside your other apps, so macOS asks you to allow it. You can change these any time in System Settings.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Re-reads every status each second, so grants made in System Settings show up live.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Permission.allCases) { permission in
                        PermissionRow(permission: permission, status: permission.status)
                    }
                }
            }
            Text("If macOS shows access is on, quit and reopen Tandem. After a rebuild, remove the old entry in System Settings and add this copy again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show this copy in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
        .padding(24)
        .frame(width: 540, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let status: Permission.Status

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(permission.title).font(.headline)
                    Text(label).font(.caption.weight(.medium)).foregroundStyle(color)
                }
                Text(permission.purpose)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if status != .granted {
                    HStack {
                        if status == .notRequested {
                            Button("Request Access") { Task { await permission.request() } }
                                .buttonStyle(PermissionButton(primary: true))
                        }
                        Button("Open System Settings") { NSWorkspace.shared.open(permission.settingsURL) }
                            .buttonStyle(PermissionButton(primary: false))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbol: String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .notRequested: "circle.dashed"
        case .denied: "xmark.octagon.fill"
        case .unavailable: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch status {
        case .granted: .green
        case .notRequested: .orange
        case .denied: .red
        case .unavailable: .secondary
        }
    }

    private var label: String {
        switch status {
        case .granted: "Allowed"
        case .notRequested: "Access needed for this copy"
        case .denied: "Denied: turn it on in System Settings"
        case .unavailable: "This build can't ask for it (missing usage description)"
        }
    }
}

private struct PermissionButton: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(primary ? Color.black : Color.primary)
            .background(primary ? Color.mint : Color.primary.opacity(0.1), in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
