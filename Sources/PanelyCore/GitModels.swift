import Foundation

public struct GitFileChange: Identifiable, Equatable, Sendable {
    public var path: String
    public var originalPath: String?
    /// First status column (index) and second (work tree), as in `git status --porcelain`.
    public var index: Character
    public var workTree: Character
    public var additions: Int?
    public var deletions: Int?
    public var isBinary = false

    public var id: String { path }

    public init(path: String, originalPath: String? = nil, index: Character, workTree: Character) {
        self.path = path; self.originalPath = originalPath; self.index = index; self.workTree = workTree
    }

    public var isUntracked: Bool { index == "?" && workTree == "?" }
    public var isConflicted: Bool {
        index == "U" || workTree == "U" || (index == "A" && workTree == "A") || (index == "D" && workTree == "D")
    }
    public var isStaged: Bool { !isUntracked && !isConflicted && index != " " && index != "!" }
    public var hasUnstaged: Bool { !isUntracked && !isConflicted && workTree != " " && workTree != "!" }

    /// Paths a stage/unstage of this entry has to touch (renames involve both names).
    public var paths: [String] { [path] + (originalPath.map { [$0] } ?? []) }

    /// One letter for the badge, for the column the user is looking at.
    public func badge(staged: Bool) -> Character {
        if isUntracked { return "U" }
        if isConflicted { return "!" }
        let c = staged ? index : workTree
        return c == "?" ? "U" : c
    }
}

public struct GitSummary: Equatable, Sendable {
    /// nil when HEAD is detached.
    public var branch: String?
    public var hasCommits = true
    public var upstream: String?
    public var upstreamGone = false
    public var ahead = 0
    public var behind = 0
    public var files: [GitFileChange] = []

    public init() {}

    public var staged: [GitFileChange] { files.filter(\.isStaged) }
    public var unstaged: [GitFileChange] { files.filter { $0.hasUnstaged || $0.isUntracked || $0.isConflicted } }
    public var changeCount: Int { files.count }
}

public struct GitBranch: Identifiable, Equatable, Sendable {
    public var name: String
    public var isCurrent: Bool
    public var id: String { name }
}

public struct GitRepositoryInfo: Equatable, Sendable {
    public var root: String
    public var gitDir: String
    /// ssh host when the repository is on another machine.
    public var host: String? = nil
}

public enum GitDiffRowKind: Equatable, Sendable {
    case hunk, context, added, removed, note
}

public struct GitDiffRow: Identifiable, Equatable, Sendable {
    public var id: Int
    public var kind: GitDiffRowKind
    public var oldLine: Int?
    public var newLine: Int?
    public var text: String
    /// Index into `GitDiff.hunks` of the hunk this row belongs to; nil for rows outside any hunk.
    public var hunk: Int? = nil
}

/// One `@@` block with its lines exactly as git printed them (prefix character included), so that it can be
/// turned back into a patch and applied on its own.
public struct GitDiffHunk: Equatable, Sendable {
    public var header: String
    public var lines: [String]
}

public struct GitDiff: Equatable, Sendable {
    public var rows: [GitDiffRow] = []
    /// Everything git printed before the first hunk (`diff --git`, `index`, `---`, `+++`, mode lines).
    public var header: [String] = []
    public var hunks: [GitDiffHunk] = []
    public var additions = 0
    public var deletions = 0
    public var truncated = false
    public var binary = false
    public init() {}

    /// Hunks can be staged, unstaged or reverted one by one only for a file that is modified in place: a created,
    /// deleted or renamed file is one change, and a cut-off diff has an incomplete last hunk.
    public var supportsHunkActions: Bool {
        !truncated && !binary && !hunks.isEmpty && !header.contains {
            $0.hasPrefix("new file mode") || $0.hasPrefix("deleted file mode") || $0.hasPrefix("rename ")
                || $0.hasPrefix("copy ") || $0.hasPrefix("similarity index")
        }
    }

    /// A patch with only hunk `index`, for `git apply`.
    public func patch(forHunk index: Int) -> String? {
        guard supportsHunkActions, hunks.indices.contains(index) else { return nil }
        let hunk = hunks[index]
        return (header + [hunk.header] + hunk.lines).joined(separator: "\n") + "\n"
    }
}

public struct GitCommit: Identifiable, Equatable, Sendable {
    public var hash: String
    public var shortHash: String
    public var author: String
    public var date: Date
    public var subject: String
    public var id: String { hash }
}

public struct GitRemote: Identifiable, Equatable, Sendable {
    public var name: String
    public var url: String
    public var id: String { name }

    public init(name: String, url: String) { self.name = name; self.url = url }

    /// The address as it may be shown: any login in it is removed, because a remote such as
    /// `https://TOKEN@github.com/owner/repo` carries a secret that must not end up on screen.
    /// For `ssh://` style addresses only the password part goes; the user name (`git@`) is harmless and useful.
    public var displayURL: String {
        guard let separator = url.range(of: "://") else { return url }
        let rest = url[separator.upperBound...]
        let end = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        let authority = rest[..<end]
        guard let at = authority.lastIndex(of: "@") else { return url }
        let scheme = url[..<separator.lowerBound].lowercased()
        let user = authority[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let login = (scheme == "http" || scheme == "https" || user.isEmpty) ? "" : user + "@"
        return String(url[..<separator.upperBound]) + login + authority[authority.index(after: at)...] + rest[end...]
    }

    /// The remote a push of the current branch goes to: the one it tracks, or `origin` for a branch that does not
    /// track anything yet (what `GitRepository.push` publishes to). nil when there is no such remote.
    public static func pushTarget(upstream: String?, among remotes: [GitRemote]) -> GitRemote? {
        if let upstream {
            return remotes.filter { upstream.hasPrefix($0.name + "/") }.max { $0.name.count < $1.name.count }
        }
        return remotes.first { $0.name == "origin" }
    }
}
