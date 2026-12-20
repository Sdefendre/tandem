import AppKit
import Testing
@testable import TandemMCP

@MainActor
struct DesktopFeedbackTests {
    /// Shows a temporary ring without capturing or interacting with another application's window.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANDEM_HIGHLIGHT_E2E"] == "1"))
    func markerAppearsAtTargetAndDismissesWithoutTakingFocus() async throws {
        let app = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let target = CGPoint(x: screen.frame.midX, y: screen.frame.height / 3)
        let original = app.keyWindow
        let dismissal = try #require(DesktopFeedback.showMarker(at: target))
        let panel = try #require(app.windows.compactMap { $0 as? NSPanel }.first {
            $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) && $0.frame.midX == target.x
        })
        #expect(abs(panel.frame.midY - (screen.frame.maxY - target.y)) < 1)
        #expect(panel.ignoresMouseEvents)
        #expect(app.keyWindow === original)
        await dismissal.value
        #expect(!panel.isVisible)
    }
}
