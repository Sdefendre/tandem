import AppKit
import ScreenCaptureKit

extension SecretRedactor {
    /// Only the blackout and encoding path can produce a screenshot for an external client.
    struct Screenshot: Sendable {
        let jpeg: Data

        init?(_ image: CGImage, display: CGRect, covering frames: [CGRect]) {
            guard let rects = SecretRedactor.pixels(frames, display: display, width: image.width, height: image.height),
                  let redacted = SecretRedactor.blackout(image, rects),
                  let data = NSBitmapImageRep(cgImage: redacted)
                    .representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { return nil }
            jpeg = data
        }
    }
}

enum Input {
    // macOS virtual key codes, independent of the current input method.
    static let codes: [String: CGKeyCode] = [
        "a":0, "s":1, "d":2, "f":3, "h":4, "g":5, "z":6, "x":7, "c":8, "v":9,
        "b":11, "q":12, "w":13, "e":14, "r":15, "y":16, "t":17, "1":18, "2":19,
        "3":20, "4":21, "6":22, "5":23, "=":24, "9":25, "7":26, "-":27, "8":28,
        "0":29, "]":30, "o":31, "u":32, "[":33, "i":34, "p":35, "return":36,
        "enter":36, "l":37, "j":38, "'":39, "k":40, ";":41, "\\":42, ",":43,
        "/":44, "n":45, "m":46, ".":47, "tab":48, "space":49, "`":50,
        "delete":51, "backspace":51, "esc":53, "escape":53, "forwarddelete":117,
        "left":123, "right":124, "down":125, "up":126
    ]

    @MainActor static func shortcut(_ string: String) -> Bool {
        var parts = string.lowercased().components(separatedBy: "+")
        guard let last = parts.popLast(), let code = codes[last] else { return false }
        var flags = CGEventFlags()
        for key in parts {
            switch key {
            case "command", "cmd": flags.insert(.maskCommand)
            case "control", "ctrl": flags.insert(.maskControl)
            case "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: return false
            }
        }
        return post(code, flags: flags)
    }

    @MainActor static func post(_ code: CGKeyCode, flags: CGEventFlags = [], units: [UniChar] = [], to pid: pid_t? = nil) -> Bool {
        // Check every HID pair, even if focus moved after the previous scalar.
        // Voice Arrows explicitly addresses its target PID instead.
        guard pid != nil || NSApp?.keyWindow == nil else { return false }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = flags
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
        return true
    }

    static func move(to destination: CGPoint) async throws {
        guard let start = CGEvent(source: nil)?.location else { throw AgentError.pointerUnavailable }
        var previous = start
        for index in 1...18 {
            try Task.checkCancellation()
            try checkPointer(expected: previous, actual: CGEvent(source: nil)?.location)
            let t = CGFloat(index) / 18
            let eased = t * t * (3 - 2 * t)
            let point = CGPoint(x: start.x + (destination.x - start.x) * eased,
                                y: start.y + (destination.y - start.y) * eased)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                    mouseButton: .left)?.post(tap: .cghidEventTap)
            previous = point
            try await Task.sleep(for: .milliseconds(15))
        }
        try checkPointer(expected: destination, actual: CGEvent(source: nil)?.location)
    }

    /// Only a real move away from where Tandem put the pointer is a takeover.
    static func checkPointer(expected: CGPoint, actual: CGPoint?) throws {
        guard let actual else { throw AgentError.pointerUnavailable }
        if pointerMoved(from: expected, to: actual) { throw AgentError.takeover }
    }

    static func pointerMoved(from expected: CGPoint, to actual: CGPoint) -> Bool {
        hypot(actual.x - expected.x, actual.y - expected.y) > 6
    }

    static func click(_ point: CGPoint) -> Bool {
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else { return false }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Posts one line-based wheel event. Amounts are clamped to 1...50 lines.
    static func scroll(direction: ScrollDirection, amount: Int) -> Bool {
        let lines = Int32(max(1, min(50, amount)))
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case .up: (lines, 0)
        case .down: (-lines, 0)
        case .left: (0, lines)
        case .right: (0, -lines)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                  wheel1: vertical, wheel2: horizontal, wheel3: 0) else { return false }
        event.post(tap: .cghidEventTap)
        return true
    }

    /// Captures `pid`'s windows on the main display and blacks out `covering`, given in global screen
    /// points. The image is discarded if another app comes to the front before or during the capture.
    static func capture(app pid: pid_t, covering frames: [CGRect]) async throws -> ActionResult {
        guard CGPreflightScreenCaptureAccess() else {
            return ActionResult("Screen Recording permission required.", failed: true)
        }
        func front() async -> Bool {
            await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        }
        do {
            let screens = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = screens.displays.first(where: { $0.displayID == CGMainDisplayID() }),
                  let target = screens.applications.first(where: { $0.processID == pid }) else {
                return ActionResult("No main display or app windows to capture.", failed: true)
            }
            let configuration = SCStreamConfiguration()
            configuration.width = display.width
            configuration.height = display.height
            // Exclude non-normal-layer windows (menus, tooltips, floating panels/popovers) that
            // kAXWindowsAttribute does not list, so uninspected overlay text is not captured.
            let nonNormal = screens.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer != 0
            }
            let filter = SCContentFilter(display: display, including: [target], exceptingWindows: nonNormal)
            try Task.checkCancellation()
            guard await front() else { return ActionResult("Focus changed. Screenshot discarded.", failed: true) }
            let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            guard await front() else { return ActionResult("Focus changed. Screenshot discarded.", failed: true) }
            if let screenshot = SecretRedactor.Screenshot(cg, display: display.frame, covering: frames) {
                let name = target.applicationName.isEmpty ? "the inspected app" : target.applicationName
                return ActionResult("Main display in points: \(display.width) x \(display.height). Shows only \(name)'s windows.",
                                    screenshot: screenshot)
            }
        } catch {
            try Task.checkCancellation()
        }
        return ActionResult("Screen capture failed.", failed: true)
    }
}
