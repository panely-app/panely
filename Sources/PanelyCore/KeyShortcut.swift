import Foundation

/// A key plus modifiers, stored by hardware key code so it does not depend on the keyboard layout.
public struct KeyShortcut: Equatable, Sendable {
    public var keyCode: Int
    public var command: Bool
    public var option: Bool
    public var control: Bool
    public var shift: Bool

    public init(keyCode: Int, command: Bool = false, option: Bool = false, control: Bool = false, shift: Bool = false) {
        self.keyCode = keyCode; self.command = command; self.option = option
        self.control = control; self.shift = shift
    }

    /// A system-wide shortcut needs ⌘, ⌥ or ⌃, otherwise it would steal ordinary typing.
    public var hasRequiredModifier: Bool { command || option || control }

    /// "ctrl+opt+49": modifiers (ctrl, opt, shift, cmd) then the key code.
    public var serialized: String {
        var parts: [String] = []
        if control { parts.append("ctrl") }
        if option { parts.append("opt") }
        if shift { parts.append("shift") }
        if command { parts.append("cmd") }
        parts.append(String(keyCode))
        return parts.joined(separator: "+")
    }

    public init?(serialized: String) {
        let parts = serialized.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, let code = Int(last), (0...127).contains(code) else { return nil }
        var shortcut = KeyShortcut(keyCode: code)
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd": shortcut.command = true
            case "opt": shortcut.option = true
            case "ctrl": shortcut.control = true
            case "shift": shortcut.shift = true
            default: return nil
            }
        }
        guard shortcut.hasRequiredModifier else { return nil }
        self = shortcut
    }
}
