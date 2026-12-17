import AppKit
import ScreenCaptureKit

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

    static func shortcut(_ string: String) -> Bool {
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

    static func post(_ code: CGKeyCode, flags: CGEventFlags = [], units: [UniChar] = []) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = flags
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            event.post(tap: .cghidEventTap)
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

    static func capture() async throws -> ActionResult {
        guard CGPreflightScreenCaptureAccess() else {
            return ActionResult("Screen Recording permission required.", failed: true)
        }
        do {
            let screens = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = screens.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                return ActionResult("No main display.", failed: true)
            }
            let configuration = SCStreamConfiguration()
            configuration.width = display.width
            configuration.height = display.height
            let own = screens.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            try Task.checkCancellation()
            let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            let bitmap = NSBitmapImageRep(cgImage: cg)
            if let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) {
                return ActionResult("Main display in points: \(display.width) x \(display.height)", image: data)
            }
        } catch {
            try Task.checkCancellation()
        }
        return ActionResult("Screen capture failed.", failed: true)
    }
}
