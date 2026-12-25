import AppKit
import Carbon.HIToolbox

/// A global shortcut in Carbon terms plus a display label.
struct HotKeySpec: Codable, Equatable, Sendable {
    var keyCode = UInt32(kVK_Space)
    var modifiers = UInt32(controlKey | optionKey)
    var label = "⌃⌥Space"

    init() {}

    /// Nil unless the event pairs ⌃ or ⌘ with a key other than Esc (Esc is reserved for stopping).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.keyCode != UInt16(kVK_Escape),
              flags.contains(.control) || flags.contains(.command) else { return nil }
        let parts: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        modifiers = 0
        label = ""
        for (flag, carbon, symbol) in parts where flags.contains(flag) {
            modifiers |= UInt32(carbon)
            label += symbol
        }
        keyCode = UInt32(event.keyCode)
        label += Self.name(of: event)
    }

    private static func name(of event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        default:
            let characters = (event.charactersIgnoringModifiers ?? "").filter { !$0.isWhitespace }
            return characters.isEmpty ? "Key \(event.keyCode)" : characters.uppercased()
        }
    }
}

/// One app-wide Carbon hot key. Works without Accessibility access.
@MainActor
final class HotKey {
    static let shared = HotKey(install: installHandler, acquire: acquireKey)
    enum Failure { case handler, unavailable }

    var onPress: () -> Void = {}
    private let install: @MainActor () -> Bool
    private let acquire: @MainActor (HotKeySpec) -> (() -> Void)?
    private var handlerInstalled = false
    private var release: (() -> Void)?

    init(install: @escaping @MainActor () -> Bool, acquire: @escaping @MainActor (HotKeySpec) -> (() -> Void)?) {
        self.install = install
        self.acquire = acquire
    }

    func register(_ spec: HotKeySpec) -> Failure? {
        if !handlerInstalled {
            guard install() else { return .handler }
            handlerInstalled = true
        }
        // Keep the old shortcut live until Carbon has accepted the replacement.
        guard let releaseNew = acquire(spec) else { return .unavailable }
        release?()
        release = releaseNew
        return nil
    }

    private static func acquireKey(_ spec: HotKeySpec) -> (() -> Void)? {
        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x544E_444D, id: 1) // 'TNDM'
        guard RegisterEventHotKey(spec.keyCode, spec.modifiers, id, GetApplicationEventTarget(), 0, &newRef) == noErr,
              let newRef else { return nil }
        return { _ = UnregisterEventHotKey(newRef) }
    }

    private static func installHandler() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &type, nil, nil) == noErr
    }
}

private func hotKeyHandler(_: EventHandlerCallRef?, _: EventRef?, _: UnsafeMutableRawPointer?) -> OSStatus {
    Task { @MainActor in HotKey.shared.onPress() }
    return noErr
}

let escapeKeyCode = UInt16(kVK_Escape)

/// Input the agent synthesizes is posted from this process, so it carries our PID as its source.
func isAgentSynthetic(_ event: NSEvent) -> Bool {
    event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
}

func isUserEscape(_ event: NSEvent) -> Bool {
    event.type == .keyDown && event.keyCode == escapeKeyCode && !event.isARepeat && !isAgentSynthetic(event)
}
