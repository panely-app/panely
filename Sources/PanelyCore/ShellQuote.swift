import Foundation

public enum ShellQuote {
    /// Single-quotes `value` so a POSIX shell reads it back unchanged.
    public static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension ShellQuote {
    private static let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-./~@%+=:,")

    /// Backslash-escapes a path the way terminals do when a file is dropped on them, which is the
    /// form programs such as Claude Code and Codex expect to find in their prompt.
    public static func escape(_ value: String) -> String {
        var result = ""
        for character in value {
            if !safe.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}
