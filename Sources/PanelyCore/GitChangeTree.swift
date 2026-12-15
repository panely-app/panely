import Foundation

public enum GitChangeTreeKind {
    case folder(expanded: Bool)
    case file(GitFileChange)
}

public struct GitChangeTreeRow: Identifiable {
    public var id: String
    public var name: String
    public var depth: Int
    public var kind: GitChangeTreeKind
    /// The file itself, or for a folder every changed file inside it (at any depth).
    public var files: [GitFileChange]
}

/// What a checkbox for a file, a folder or the whole list shows: nothing staged, some of it, or all of it.
public enum GitChangeSelection: Equatable, Sendable {
    case none, partial, all

    /// A file counts as fully staged only when it has no further changes on top of what is staged; one that has
    /// both is partial. Conflicted and untracked files are never staged.
    public static func of(_ files: [GitFileChange]) -> GitChangeSelection {
        guard !files.isEmpty else { return .none }
        var everything = true, something = false
        for file in files {
            let rest = file.hasUnstaged || file.isUntracked || file.isConflicted
            if file.isStaged { something = true }
            if !file.isStaged || rest { everything = false }
        }
        return everything ? .all : (something ? .partial : .none)
    }
}

/// Flattens changed files into folder/file rows for an outline view. Folders come first, each level is
/// sorted by name, and folders whose id is in `collapsed` hide their contents.
public enum GitChangeTree {
    private final class Node {
        var folders: [String: Node] = [:]
        var files: [GitFileChange] = []

        func everyFile() -> [GitFileChange] { files + folders.values.flatMap { $0.everyFile() } }
    }

    /// `prefix` keeps row ids unique when several trees (staged, unstaged) share one list.
    public static func rows(for files: [GitFileChange], prefix: String, collapsed: Set<String>) -> [GitChangeTreeRow] {
        let root = Node()
        for file in files {
            var node = root
            for part in file.path.split(separator: "/").dropLast() {
                let name = String(part)
                if let next = node.folders[name] { node = next } else {
                    let next = Node()
                    node.folders[name] = next
                    node = next
                }
            }
            node.files.append(file)
        }
        var rows: [GitChangeTreeRow] = []
        flatten(root, path: "", depth: 0, prefix: prefix, collapsed: collapsed, into: &rows)
        return rows
    }

    private static func flatten(
        _ node: Node, path: String, depth: Int, prefix: String, collapsed: Set<String>, into rows: inout [GitChangeTreeRow]
    ) {
        for name in node.folders.keys.sorted(by: { $0.lowercased() < $1.lowercased() }) {
            let full = path + name + "/"
            let id = prefix + "dir:" + full
            let open = !collapsed.contains(id)
            rows.append(GitChangeTreeRow(
                id: id, name: name, depth: depth, kind: .folder(expanded: open), files: node.folders[name]?.everyFile() ?? []
            ))
            if open, let child = node.folders[name] {
                flatten(child, path: full, depth: depth + 1, prefix: prefix, collapsed: collapsed, into: &rows)
            }
        }
        let sorted = node.files.sorted {
            ($0.path as NSString).lastPathComponent.lowercased() < ($1.path as NSString).lastPathComponent.lowercased()
        }
        for file in sorted {
            rows.append(GitChangeTreeRow(
                id: prefix + "file:" + file.path, name: (file.path as NSString).lastPathComponent,
                depth: depth, kind: .file(file), files: [file]
            ))
        }
    }
}
