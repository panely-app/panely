import Foundation

public enum GitStatusParser {
    /// Parses `git status --porcelain=v1 -z --branch` output.
    public static func parse(_ data: Data) -> GitSummary {
        var summary = GitSummary()
        let entries = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var i = 0
        while i < entries.count {
            let entry = entries[i]
            i += 1
            if entry.hasPrefix("## ") {
                parseHeader(String(entry.dropFirst(3)), into: &summary)
                continue
            }
            let chars = Array(entry)
            guard chars.count > 3 else { continue }
            let x = chars[0], y = chars[1]
            var change = GitFileChange(path: String(chars[3...]), index: x, workTree: y)
            if x == "R" || x == "C" || y == "R" || y == "C", i < entries.count {
                change.originalPath = entries[i]
                i += 1
            }
            summary.files.append(change)
        }
        return summary
    }

    static func parseHeader(_ header: String, into summary: inout GitSummary) {
        for prefix in ["No commits yet on ", "Initial commit on "] where header.hasPrefix(prefix) {
            summary.branch = String(header.dropFirst(prefix.count))
            summary.hasCommits = false
            return
        }
        if header == "HEAD (no branch)" { summary.branch = nil; return }
        var names = header
        var tracking = ""
        if let r = header.range(of: " [") {
            names = String(header[..<r.lowerBound])
            tracking = String(header[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "]"))
        }
        if let r = names.range(of: "...") {
            summary.branch = String(names[..<r.lowerBound])
            summary.upstream = String(names[r.upperBound...])
        } else {
            summary.branch = names
        }
        for part in tracking.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part == "gone" { summary.upstreamGone = true }
            else if part.hasPrefix("ahead "), let n = Int(part.dropFirst(6)) { summary.ahead = n }
            else if part.hasPrefix("behind "), let n = Int(part.dropFirst(7)) { summary.behind = n }
        }
    }
}

public struct GitLineStats: Equatable, Sendable {
    /// nil for binary files.
    public var additions: Int?
    public var deletions: Int?
}

public enum GitNumstatParser {
    /// Parses `git diff --numstat -z --no-renames` output into path -> stats.
    public static func parse(_ data: Data) -> [String: GitLineStats] {
        var result: [String: GitLineStats] = [:]
        for raw in data.split(separator: 0, omittingEmptySubsequences: true) {
            let parts = String(decoding: raw, as: UTF8.self).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            result[String(parts[2])] = GitLineStats(additions: Int(parts[0]), deletions: Int(parts[1]))
        }
        return result
    }
}

public enum GitDiffParser {
    public static func parse(_ text: String, truncated: Bool = false, rowLimit: Int = 20_000) -> GitDiff {
        var diff = GitDiff()
        diff.truncated = truncated
        var oldLine = 0, newLine = 0
        var inHunk = false
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }

        func add(_ kind: GitDiffRowKind, old: Int?, new: Int?, _ text: String) {
            diff.rows.append(GitDiffRow(
                id: diff.rows.count, kind: kind, oldLine: old, newLine: new, text: text,
                hunk: inHunk ? diff.hunks.count - 1 : nil
            ))
        }

        var sawHunk = false
        for line in lines {
            if diff.rows.count >= rowLimit { diff.truncated = true; break }
            if line.hasPrefix("diff --git ") { inHunk = false; if !sawHunk { diff.header = [String(line)] }; continue }
            if line.hasPrefix("Binary files "), line.hasSuffix(" differ") { diff.binary = true; continue }
            if line.hasPrefix("@@") {
                if let (o, n) = hunkStarts(line) { oldLine = o; newLine = n }
                inHunk = true
                sawHunk = true
                diff.hunks.append(GitDiffHunk(header: String(line), lines: []))
                add(.hunk, old: nil, new: nil, String(line))
                continue
            }
            if !inHunk && !sawHunk { diff.header.append(String(line)) }
            guard inHunk else { continue }
            diff.hunks[diff.hunks.count - 1].lines.append(String(line))
            switch line.first {
            case "+":
                add(.added, old: nil, new: newLine, String(line.dropFirst())); newLine += 1; diff.additions += 1
            case "-":
                add(.removed, old: oldLine, new: nil, String(line.dropFirst())); oldLine += 1; diff.deletions += 1
            case "\\":
                add(.note, old: nil, new: nil, String(line.dropFirst(2)))
            default:
                add(.context, old: oldLine, new: newLine, String(line.dropFirst())); oldLine += 1; newLine += 1
            }
        }
        return diff
    }

    /// "@@ -12,5 +14,6 @@ ctx" -> (12, 14)
    static func hunkStarts(_ header: Substring) -> (Int, Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func start(_ s: Substring) -> Int? { Int(s.dropFirst().split(separator: ",").first ?? "") }
        guard let o = start(parts[1]), let n = start(parts[2]) else { return nil }
        return (o, n)
    }
}

public enum GitLogParser {
    /// Format string for `git log --format=`, parsed by `parse`.
    public static let format = "%H%x1f%h%x1f%an%x1f%at%x1f%s%x1e"

    public static func parse(_ data: Data) -> [GitCommit] {
        String(decoding: data, as: UTF8.self).split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let seconds = TimeInterval(fields[3]) else { return nil }
            return GitCommit(
                hash: String(fields[0]).trimmingCharacters(in: .whitespacesAndNewlines),
                shortHash: String(fields[1]), author: String(fields[2]),
                date: Date(timeIntervalSince1970: seconds), subject: String(fields[4])
            )
        }
    }
}

public enum GitRemoteParser {
    /// Parses `git config --get-regexp '^remote\..+\.url$'`: lines such as `remote.origin.url git@host:owner/repo.git`.
    public static func parse(_ data: Data) -> [GitRemote] {
        var seen = Set<String>(), result: [GitRemote] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("remote."), let space = line.firstIndex(of: " ") else { continue }
            let key = line[..<space]
            guard key.hasSuffix(".url") else { continue }
            let name = String(key.dropFirst("remote.".count).dropLast(".url".count))
            let url = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !url.isEmpty, seen.insert(name).inserted { result.append(GitRemote(name: name, url: url)) }
        }
        return result.sorted { ($0.name == "origin" ? 0 : 1, $0.name) < ($1.name == "origin" ? 0 : 1, $1.name) }
    }
}
