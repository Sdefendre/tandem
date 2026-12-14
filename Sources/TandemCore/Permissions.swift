import ApplicationServices
import AVFoundation
import EventKit
import Speech

public enum Permissions {
    public static func report() {
        let fields: [String: Any] = [
            "bundle": Bundle.main.bundleIdentifier ?? "CLI",
            "AXIsProcessTrusted": AXIsProcessTrusted(),
            "CGPreflightScreenCaptureAccess": CGPreflightScreenCaptureAccess(),
            "microphone": AVCaptureDevice.authorizationStatus(for: .audio).rawValue,
            "speech": SFSpeechRecognizer.authorizationStatus().rawValue,
            "calendar": EKEventStore.authorizationStatus(for: .event).rawValue
        ]
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
}
