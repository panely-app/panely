import AppKit
import Carbon.HIToolbox
import PanelyCore

/// A system-wide shortcut (Carbon hot key): works while other apps are active and needs no
/// Accessibility permission.
@MainActor
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private static var action: (@MainActor () -> Void)?
    private static var handler: EventHandlerRef?

    /// Returns false when the system or another app already owns the combination.
    func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> Bool {
        unregister()
        Self.installHandlerIfNeeded()
        var modifiers: UInt32 = 0
        if shortcut.command { modifiers |= UInt32(cmdKey) }
        if shortcut.option { modifiers |= UInt32(optionKey) }
        if shortcut.control { modifiers |= UInt32(controlKey) }
        if shortcut.shift { modifiers |= UInt32(shiftKey) }
        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x504E4C59), id: 1) // 'PNLY'
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), modifiers, id, GetApplicationEventTarget(), 0, &newRef
        )
        guard status == noErr, let newRef else { return false }
        ref = newRef
        Self.action = action
        return true
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.action = nil
    }

    private static func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.action?() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}

enum ShortcutLabel {
    static func text(_ shortcut: KeyShortcut) -> String {
        (shortcut.control ? "⌃" : "") + (shortcut.option ? "⌥" : "") + (shortcut.shift ? "⇧" : "")
            + (shortcut.command ? "⌘" : "") + keyName(shortcut.keyCode)
    }

    private static let special: [Int: String] = [
        49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 53: "Esc", 51: "Delete", 117: "⌦",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    static func keyName(_ code: Int) -> String {
        if let name = special[code] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = unsafeBitCast(property, to: CFData.self)
        let layout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
            layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars
        )
        guard status == noErr, length > 0 else { return "Key \(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}
