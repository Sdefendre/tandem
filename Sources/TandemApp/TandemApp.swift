import AppKit
import SwiftUI
import TandemCore

@main
struct TandemMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model)
        } label: {
            Image(systemName: appDelegate.model.isRunning ? "bicycle.circle.fill" : "bicycle")
                .accessibilityLabel("Tandem")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--permissions") {
            Permissions.report()
            exit(0)
        }
        model.launch()
        if Permission.accessibility.status == .granted || CommandLine.arguments.contains("--show-panel") {
            model.showPanel()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.annotations.clear()
    }
}

private struct MenuContent: View {
    let model: AppModel

    var body: some View {
        Button("Show or Hide Tandem" + (model.hotKey.map { "  \($0.label)" } ?? "")) { model.togglePanel() }
        Button("Show Launcher") {
            model.launcher.show()
            model.showPanel()
        }.disabled(model.isRunning || model.isListening || model.arrowApp != nil || model.guideOnly || model.settings.liveVision)
        Button("Dictate a Task") {
            model.showPanel()
            model.toggleListening()
        }.disabled(model.isRunning || model.isListening || model.arrowApp != nil)
        if model.arrowApp != nil {
            Button("Stop Voice Arrows") { model.stopListening() }
        } else {
            Button("Start Voice Arrows") { model.startVoiceArrows() }
                .disabled(model.isRunning || model.isListening || !model.runSettings.permits("key_combo"))
        }
        Toggle("Run After Speaking", isOn: Binding(
            get: { model.runAfterSpeaking },
            set: { model.runAfterSpeaking = $0 }
        )).disabled(model.isListening || model.isRunning || model.arrowApp != nil)
        if model.isRunning {
            Button("Stop Task") { model.stop() }
        }
        Divider()
        // Opening a window activates Tandem, which would steal focus from the target mid-task.
        Button("Permissions…") { model.showPermissions() }.disabled(model.isRunning || model.isListening || model.arrowApp != nil)
        Button("Launcher Settings…") { model.showLauncherSettings() }
            .disabled(model.isRunning || model.isListening || model.arrowApp != nil)
        Button("Settings…") { model.showSettings() }
            .keyboardShortcut(",")
            .disabled(model.isRunning || model.isListening || model.arrowApp != nil)
        Divider()
        Button("Quit Tandem") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// Regular windows (settings, permissions) built fresh each time they are opened.
@MainActor
final class WindowHost {
    private var windows: [String: NSWindow] = [:]

    func show<Content: View>(_ id: String, title: String, @ViewBuilder content: () -> Content) {
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
        } else {
            window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
            window.title = title
            window.isReleasedWhenClosed = false
            windows[id] = window
        }
        if !window.isVisible {
            let controller = NSHostingController(rootView: content())
            window.contentViewController = controller
            window.setContentSize(controller.view.fittingSize)
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
