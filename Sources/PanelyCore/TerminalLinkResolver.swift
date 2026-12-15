import Foundation

/// Works out which file or folder a path printed in the terminal refers to, so the same answer decides
/// whether a hovered word is a link and what a click opens.
public enum TerminalLinkResolver {
    public struct Target: Equatable, Sendable {
        public var path: String
        public var line: Int?
        public var column: Int?
        public var isDirectory: Bool
    }

    /// nil when nothing exists at the path, true for a folder, false for a file.
    public typealias Probe = (String) -> Bool?

    public static func diskProbe(_ path: String) -> Bool? {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) ? isDirectory.boolValue : nil
    }

    /// An absolute or `~` path is looked at as it is; a relative one is tried in each of `roots` in turn (the
    /// shell's folder first, then the project's). A trailing `:line[:column]` is split off, and sentence
    /// punctuation stuck to the end (`out/en.`) is dropped when the path as printed does not exist.
    public static func resolve(_ link: String, roots: [String], probe: Probe = diskProbe) -> Target? {
        for text in variants(of: link) {
            let expanded = (text as NSString).expandingTildeInPath
            let candidates = expanded.hasPrefix("/") ? [expanded] : roots.map { ($0 as NSString).appendingPathComponent(expanded) }
            for candidate in candidates {
                if let isDirectory = probe(candidate) {
                    return Target(path: candidate, line: nil, column: nil, isDirectory: isDirectory)
                }
                if let range = candidate.range(of: #":[0-9]+(?::[0-9]+)?$"#, options: .regularExpression) {
                    let numbers = candidate[range].split(separator: ":").compactMap { Int($0) }
                    let bare = String(candidate[..<range.lowerBound])
                    if let isDirectory = probe(bare) {
                        return Target(path: bare, line: numbers.first, column: numbers.count > 1 ? numbers[1] : nil, isDirectory: isDirectory)
                    }
                }
            }
        }
        return nil
    }

    /// The link as printed, then with trailing punctuation taken off one character at a time.
    private static func variants(of link: String) -> [String] {
        var result = [link]
        var trimmed = link
        while let last = trimmed.last, ".,;:)]}'\"".contains(last) {
            trimmed.removeLast()
            if !trimmed.isEmpty { result.append(trimmed) }
        }
        return result
    }
}
