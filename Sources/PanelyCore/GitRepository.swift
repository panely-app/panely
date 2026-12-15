import Foundation

public struct GitRepository: Sendable {
    /// Work tree root.
    public let path: String
    /// ssh host the repository is on; nil for a repository on this Mac.
    public let host: String?

    public init(path: String, host: String? = nil) { self.path = path; self.host = host }

    /// Finds the repository containing `directory`, or nil when it is not inside a work tree.
    public static func locate(_ directory: String, host: String? = nil) -> GitRepositoryInfo? {
        try? locateOrThrow(directory, host: host)
    }

    /// Like `locate`, but says why it failed (not a repository, host unreachable, ...).
    public static func locateOrThrow(_ directory: String, host: String? = nil) throws -> GitRepositoryInfo {
        let out = try GitRunner.run(["rev-parse", "--show-toplevel", "--absolute-git-dir"], at: directory, host: host)
        let lines = out.text.split(separator: "\n").map(String.init)
        guard lines.count == 2 else { throw GitError("Not a Git repository") }
        return GitRepositoryInfo(root: lines[0], gitDir: lines[1], host: host)
    }

    @discardableResult
    private func git(_ args: [String], timeout: TimeInterval = 20, accepting: Set<Int32> = [0]) throws -> GitOutput {
        try GitRunner.run(args, at: path, host: host, timeout: timeout, accepting: accepting)
    }

    // MARK: Reading

    public func summary() throws -> GitSummary {
        var summary = GitStatusParser.parse(
            try git(["status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all"]).data
        )
        let unstaged = GitNumstatParser.parse(try git(["diff", "--numstat", "-z", "--no-renames"]).data)
        let staged = GitNumstatParser.parse(try git(["diff", "--cached", "--numstat", "-z", "--no-renames"]).data)
        var untrackedBudget = 200
        for i in summary.files.indices {
            let file = summary.files[i]
            var stats: [GitLineStats] = [unstaged[file.path], staged[file.path]].compactMap { $0 }
            if file.isUntracked, untrackedBudget > 0, host == nil { // counting lines would mean reading the remote file
                untrackedBudget -= 1
                if let s = untrackedStats(file.path) { stats.append(s) }
            }
            if stats.contains(where: { $0.additions == nil }) {
                summary.files[i].isBinary = true
            } else if !stats.isEmpty {
                summary.files[i].additions = stats.compactMap(\.additions).reduce(0, +)
                summary.files[i].deletions = stats.compactMap(\.deletions).reduce(0, +)
            }
        }
        return summary
    }

    private func untrackedStats(_ relative: String) -> GitLineStats? {
        let url = URL(fileURLWithPath: path).appendingPathComponent(relative)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) <= 1_000_000,
              let data = try? Data(contentsOf: url) else { return nil }
        if data.prefix(8000).contains(0) { return GitLineStats(additions: nil, deletions: nil) }
        let newlines = data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let lines = newlines + (data.isEmpty || data.last == 10 ? 0 : 1)
        return GitLineStats(additions: lines, deletions: 0)
    }

    public func branches() throws -> [GitBranch] {
        let out = try git(["for-each-ref", "--format=%(refname:short)%09%(HEAD)", "refs/heads/"])
        return out.text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return GitBranch(name: String(parts[0]), isCurrent: parts[1] == "*")
        }
    }

    /// The configured remotes with their fetch addresses, `origin` first; empty when there are none.
    public func remotes() throws -> [GitRemote] {
        // `git config` exits 1 when nothing matches.
        GitRemoteParser.parse(try git(["config", "--get-regexp", #"^remote\..+\.url$"#], accepting: [0, 1]).data)
    }

    /// Most recent commits on the current branch; throws before the first commit.
    public func log(limit: Int = 100) throws -> [GitCommit] {
        GitLogParser.parse(try git(["log", "-n", String(limit), "--format=" + GitLogParser.format]).data)
    }

    public func diff(path file: String, staged: Bool, untracked: Bool, lineLimit: Int = 20_000) throws -> GitDiff {
        var args = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"]
        if untracked {
            args += ["--no-index", "--", "/dev/null", file]
        } else {
            if staged { args.append("--cached") }
            args += ["--", file]
        }
        // `diff --no-index` exits 1 when the files differ.
        let out = try GitRunner.run(args, at: path, host: host, timeout: 30, limit: 2 * 1024 * 1024, accepting: untracked ? [0, 1] : [0])
        return GitDiffParser.parse(out.text, truncated: out.truncated, rowLimit: lineLimit)
    }

    // MARK: Hunks

    /// Applies a patch from `GitDiff.patch(forHunk:)`: `cached` targets the index (stage), `reverse` undoes it
    /// (unstage with `cached`, revert in the work tree without).
    public func applyPatch(_ patch: String, cached: Bool, reverse: Bool) throws {
        var args = ["apply", "--whitespace=nowarn"]
        if cached { args.append("--cached") }
        if reverse { args.append("--reverse") }
        args.append("-")
        try GitRunner.run(args, at: path, host: host, input: Data(patch.utf8), timeout: 30)
    }

    // MARK: Staging

    public func stage(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try git(["add", "--"] + paths)
    }

    public func stageAll() throws { try git(["add", "-A"]) }

    public func unstage(_ paths: [String], hasCommits: Bool) throws {
        guard !paths.isEmpty else { return }
        // Before the first commit there is no HEAD to restore from.
        try git(hasCommits ? ["restore", "--staged", "--"] + paths : ["rm", "--cached", "-r", "-q", "--"] + paths)
    }

    /// Throws away the file's changes, staged and unstaged. Cannot be undone.
    public func discard(_ change: GitFileChange) throws {
        if change.isConflicted { throw GitError("Resolve the conflict in \(change.path) in a terminal first") }
        if change.isUntracked {
            try git(["clean", "-f", "-q", "--", change.path])
        } else if change.index == "A" || change.index == "R" || change.index == "C" {
            try git(["rm", "-f", "-q", "--", change.path])
            if let original = change.originalPath, change.index != "C" {
                try git(["restore", "--source=HEAD", "--staged", "--worktree", "--", original])
            }
        } else {
            try git(["restore", "--source=HEAD", "--staged", "--worktree", "--", change.path])
        }
    }

    // MARK: Committing

    /// Commits what is staged, or everything when `includeUnstaged`. Returns the short hash.
    @discardableResult
    public func commit(message: String, includeUnstaged: Bool) throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitError("Enter a commit message") }
        if includeUnstaged { try stageAll() }
        let status = GitStatusParser.parse(
            try git(["status", "--porcelain=v1", "-z", "--branch"]).data
        )
        if status.files.contains(where: \.isConflicted) { throw GitError("Resolve merge conflicts before committing") }
        guard !status.staged.isEmpty else { throw GitError("Nothing is staged to commit") }
        try git(["commit", "-q", "-m", trimmed], timeout: 120)
        return try git(["rev-parse", "--short", "HEAD"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Commits, then pushes. When only the push fails the commit stays, and the error says so.
    @discardableResult
    public func commitAndPush(message: String, includeUnstaged: Bool, branch: String?, hasUpstream: Bool) throws -> String {
        let hash = try commit(message: message, includeUnstaged: includeUnstaged)
        do { try push(branch: branch, hasUpstream: hasUpstream) } catch {
            throw GitPushAfterCommitError(hash: hash, reason: error.localizedDescription)
        }
        return hash
    }

    // MARK: Remote

    /// Updates the remote-tracking branches so ahead/behind is current.
    public func fetch() throws { try git(["fetch", "--quiet"], timeout: 60) }

    /// Pushes the current branch, publishing it to `origin` first when it has no upstream yet.
    public func push(branch: String?, hasUpstream: Bool) throws {
        if hasUpstream {
            try git(["push"], timeout: 120)
        } else if let branch {
            try git(["push", "--set-upstream", "origin", branch], timeout: 120)
        } else {
            throw GitError("Switch to a branch before pushing")
        }
    }

    /// Fast-forward only, so a pull never starts a merge or rebase the user has to resolve in a terminal.
    public func pull() throws { try git(["pull", "--ff-only"], timeout: 120) }

    // MARK: Branches

    public func validateBranchName(_ name: String) throws {
        guard !name.isEmpty, (try? git(["check-ref-format", "--branch", name])) != nil else {
            throw GitError("“\(name)” is not a valid branch name")
        }
    }

    public func switchBranch(_ name: String) throws { try git(["switch", name]) }

    public func createBranch(_ name: String) throws {
        try validateBranchName(name)
        try git(["switch", "-c", name])
    }

    public func deleteBranch(_ name: String, force: Bool = false) throws {
        try git(["branch", force ? "-D" : "-d", name])
    }
}

/// The commit was made but pushing it failed, so the work is safe locally and only the upload is missing.
public struct GitPushAfterCommitError: Error, LocalizedError, Equatable, Sendable {
    public let hash: String
    public let reason: String
    public var errorDescription: String? { "Committed \(hash), but the push failed: \(reason)" }
}
