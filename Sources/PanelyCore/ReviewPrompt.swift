import Foundation

/// A note the user left on one line of a diff, to be handed to the coding agent in the terminal.
public struct DiffComment: Identifiable, Equatable, Sendable {
    public enum Side: Sendable { case added, removed, context }

    public var id = UUID()
    public var path: String
    /// New-file line for an added or unchanged line, old-file line for a removed one.
    public var line: Int
    public var side: Side
    /// The text of that line, so the agent can find it even after the file has moved on.
    public var snippet: String
    public var text: String

    public init(path: String, line: Int, side: Side, snippet: String, text: String) {
        self.path = path; self.line = line; self.side = side; self.snippet = snippet; self.text = text
    }
}

public enum ReviewPrompt {
    /// The comments as a prompt, ordered by file and line:
    ///
    ///     Please address these review comments on my uncommitted changes:
    ///
    ///     1. Sources/A.swift:42 — `let a = 1`
    ///        Why not a constant?
    public static func text(for comments: [DiffComment]) -> String {
        guard !comments.isEmpty else { return "" }
        let ordered = comments.enumerated()
            .sorted { ($0.element.path, $0.element.line, $0.offset) < ($1.element.path, $1.element.line, $1.offset) }
            .map(\.element)
        var lines = ["Please address these review comments on my uncommitted changes:", ""]
        for (index, comment) in ordered.enumerated() {
            let place = comment.side == .removed ? "\(comment.path) (removed line \(comment.line))" : "\(comment.path):\(comment.line)"
            let snippet = shortened(comment.snippet)
            lines.append("\(index + 1). \(place)" + (snippet.isEmpty ? "" : " — `\(snippet)`"))
            let note = comment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            for part in note.split(separator: "\n", omittingEmptySubsequences: false) { lines.append("   " + part) }
            lines.append("")
        }
        lines.removeLast()
        return lines.joined(separator: "\n")
    }

    /// One line of code made safe to quote: trimmed, no backticks (they would end the quote), at most 100 characters.
    static func shortened(_ code: String) -> String {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "`", with: "'")
        return clean.count > 100 ? String(clean.prefix(100)) + "…" : clean
    }
}
