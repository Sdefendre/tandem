import AppKit
import Testing
@testable import TandemApp

@MainActor
struct HotKeyTests {
    @Test func handlerFailureDoesNotClaimAConflictOrRegisterAnInertShortcut() throws {
        var installs = 0
        var attempts = 0
        let shortcut = HotKey(install: {
            installs += 1
            return installs > 1
        }, acquire: { _ in
            attempts += 1
            return {}
        })
        let app = AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), shortcut: shortcut)
        app.startHotKey()
        #expect(attempts == 0)
        #expect(app.hotKey == nil)
        #expect(app.hotKeyError?.contains("install the shortcut handler") == true)
        #expect(app.hotKeyError?.contains("No shortcut is active") == true)

        app.resetHotKey()
        #expect(installs == 2 && attempts == 1)
        #expect(app.hotKey == HotKeySpec())
        #expect(app.hotKeyError == nil)
    }

    @Test func unavailableShortcutAtLaunchDoesNotAdvertiseAnActiveBinding() throws {
        let shortcut = HotKey(install: { true }, acquire: { _ in nil })
        let app = AppModel(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), shortcut: shortcut)
        app.startHotKey()
        #expect(app.hotKey == nil)
        #expect(app.hotKeyError?.contains("⌃⌥Space is unavailable. No shortcut is active.") == true)
    }

    @Test func failedResetKeepsTheSavedShortcutLiveUntilReplacementSucceeds() throws {
        _ = NSApplication.shared
        var saved = HotKeySpec()
        saved.keyCode = 36
        saved.label = "⌃⌥Return"
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let data = try JSONEncoder().encode(saved)
        defaults.set(data, forKey: "hotKey")
        var active = Set<UInt32>()
        var rejectNextReset = true
        let shortcut = HotKey(install: { true }, acquire: { spec in
            if rejectNextReset && spec == HotKeySpec() {
                rejectNextReset = false
                return nil
            }
            active.insert(spec.keyCode)
            return { active.remove(spec.keyCode) }
        })
        let app = AppModel(defaults: defaults, shortcut: shortcut)
        app.startHotKey()
        app.resetHotKey()
        #expect(app.hotKey == saved)
        #expect(app.hotKeyError?.contains("⌃⌥Space is unavailable. ⌃⌥Return is still active.") == true)
        #expect(defaults.data(forKey: "hotKey") == data)

        // The retained key still reaches the app. During recording it cancels capture.
        app.recordHotKey()
        defer { app.cancelHotKeyRecording() }
        try #require(app.isRecordingHotKey && active == [saved.keyCode])
        shortcut.onPress()
        #expect(!app.isRecordingHotKey)
        #expect(active == [saved.keyCode])

        app.resetHotKey()
        #expect(active == [HotKeySpec().keyCode])
        #expect(app.hotKeyError == nil)
        let updated = try #require(defaults.data(forKey: "hotKey"))
        #expect(try JSONDecoder().decode(HotKeySpec.self, from: updated) == HotKeySpec())
    }
}
