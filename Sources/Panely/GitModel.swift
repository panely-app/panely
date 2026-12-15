import Foundation
import PanelyCore

struct DiffTarget: Equatable {
    var path: String
    var staged: Bool
}

/// Git state for the repository containing the current terminal's directory.
/// All git work runs off the main thread; refreshes are coalesced and driven by a file watcher.
@MainActor
final class GitModel: ObservableObject {
    @Published private(set) var info: GitRepositoryInfo?
    @Published private(set) var summary: GitSummary?
    @Published private(set) var branches: [GitBranch] = []
    @Published private(set) var commits: [GitCommit] = []
    @Published private(set) var remotes: [GitRemote] = []
    /// Notes left on diff lines, waiting to be sent to the agent. Not saved: they only make sense for the changes at hand.
    @Published private(set) var comments: [DiffComment] = []
    /// Bumped after every successful refresh so open diffs reload.
    @Published private(set) var generation = 0
    @Published private(set) var busy = false
    @Published var showChanges = false
    @Published var diffTarget: DiffTarget?
    @Published var errorMessage: String?
    /// Why a server's repository cannot be read (host unreachable, not a repository, ...); nil for local ones.
    @Published private(set) var unavailable: String?

    private var watcher: RepositoryWatcher?
    private var contextPath: String?
    private var contextHost: String?
    /// A repository on a server has no file watcher, so a timer re-reads it and retries a lost connection.
    private var remoteTimer: Timer?
    private var lastFetch = Date.distantPast
    private var contextToken = 0
    private var refreshing = false
    private var refreshPending = false

    var repository: GitRepository? { info.map { GitRepository(path: $0.root, host: $0.host) } }

    // MARK: Context

    func setContext(_ path: String?, host: String? = nil) {
        guard path != contextPath || host != contextHost else { return }
        contextPath = path
        contextHost = host
        locate()
        remoteTimer?.invalidate()
        remoteTimer = nil
        guard host != nil else { return }
        remoteTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.info == nil { self.locate() } else { self.refresh() }
            }
        }
    }

    /// The refresh button: look for the repository again when there was none (or the server was unreachable).
    func reload() {
        if info == nil { locate() } else { refresh(fetching: true) }
    }

    private func locate() {
        contextToken += 1
        let token = contextToken
        guard let path = contextPath else { unavailable = nil; apply(info: nil); return }
        let host = contextHost
        Task.detached {
            let result = Result { try GitRepository.locateOrThrow(path, host: host) }
            await MainActor.run { [weak self] in
                guard let self, self.contextToken == token else { return }
                switch result {
                case .success(let located):
                    self.unavailable = nil
                    self.apply(info: located)
                case .failure(let error):
                    self.unavailable = host == nil ? nil : error.localizedDescription
                    self.apply(info: nil)
                }
            }
        }
    }

    private func apply(info newInfo: GitRepositoryInfo?) {
        if newInfo == info { refresh(); return }
        watcher?.stop()
        watcher = nil
        info = newInfo
        summary = nil
        branches = []
        commits = []
        remotes = []
        comments = []
        diffTarget = nil
        guard let newInfo else { return }
        if newInfo.host == nil {
            watcher = RepositoryWatcher(info: newInfo) { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    // MARK: Refresh

    /// `fetching` also updates a server's remote-tracking branches, which otherwise happens every 90 seconds.
    func refresh(fetching force: Bool = false) {
        guard let info else { return }
        if refreshing { refreshPending = true; return }
        refreshing = true
        let repo = GitRepository(path: info.root, host: info.host)
        let fetch = info.host != nil && (force || Date().timeIntervalSince(lastFetch) > 90)
        if fetch { lastFetch = Date() }
        Task.detached {
            if fetch { try? repo.fetch() }
            let result = Result { (try repo.summary(), try repo.branches(), (try? repo.log()) ?? [], (try? repo.remotes()) ?? []) }
            await MainActor.run { [weak self] in self?.finishRefresh(result, root: info.root) }
        }
    }

    private func finishRefresh(_ result: Result<(GitSummary, [GitBranch], [GitCommit], [GitRemote]), Error>, root: String) {
        refreshing = false
        if info?.root == root, case .success(let (summary, branches, commits, remotes)) = result {
            if self.summary != summary { self.summary = summary }
            if self.branches != branches { self.branches = branches }
            if self.commits != commits { self.commits = commits }
            if self.remotes != remotes { self.remotes = remotes }
            generation += 1
        }
        if refreshPending { refreshPending = false; refresh() }
    }

    // MARK: Actions

    private func perform(
        _ work: @escaping @Sendable (GitRepository) throws -> Void,
        onSuccess: (@MainActor () -> Void)? = nil
    ) {
        guard let repo = repository else { return }
        busy = true
        Task.detached {
            let failure: String? = {
                do { try work(repo); return nil } catch { return error.localizedDescription }
            }()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                if let failure { self.errorMessage = failure } else { onSuccess?() }
                self.refresh()
            }
        }
    }

    private var hasCommits: Bool { summary?.hasCommits ?? true }

    func stage(_ change: GitFileChange) { perform { try $0.stage(change.paths) } }
    func stageAll() { perform { try $0.stageAll() } }

    func unstage(_ change: GitFileChange) {
        let commits = hasCommits
        perform { try $0.unstage(change.paths, hasCommits: commits) }
    }

    func unstageAll() {
        guard let staged = summary?.staged, !staged.isEmpty else { return }
        let paths = staged.flatMap(\.paths)
        let commits = hasCommits
        perform { try $0.unstage(paths, hasCommits: commits) }
    }

    func discard(_ change: GitFileChange) {
        if diffTarget?.path == change.path { diffTarget = nil }
        perform { try $0.discard(change) }
    }

    func discardAllUnstaged() {
        guard let files = summary?.unstaged, !files.isEmpty else { return }
        diffTarget = nil
        perform { repo in for file in files { try repo.discard(file) } }
    }

    /// Ticks or unticks files (or a whole folder): when everything given is fully staged it is unstaged, otherwise
    /// whatever is not fully staged yet gets staged. Conflicted files are left alone; they need resolving first.
    func toggleStaged(_ files: [GitFileChange]) {
        let candidates = files.filter { !$0.isConflicted }
        guard !candidates.isEmpty else { return }
        if GitChangeSelection.of(candidates) == .all {
            let paths = candidates.flatMap(\.paths), commits = hasCommits
            perform { try $0.unstage(paths, hasCommits: commits) }
        } else {
            let paths = candidates.filter { GitChangeSelection.of([$0]) != .all }.flatMap(\.paths)
            perform { try $0.stage(paths) }
        }
    }

    /// Commits what is staged and pushes it. If only the push fails the commit stays and `onSuccess` still runs,
    /// so the message box empties; the error says the push is what failed.
    func commitAndPush(message: String, onSuccess: @escaping @MainActor () -> Void) {
        guard let repo = repository else { return }
        let branch = summary?.branch, hasUpstream = summary?.upstream != nil && summary?.upstreamGone != true
        busy = true
        Task.detached {
            let outcome: (committed: Bool, failure: String?) = {
                do {
                    try repo.commitAndPush(message: message, includeUnstaged: false, branch: branch, hasUpstream: hasUpstream)
                    return (true, nil)
                } catch let error as GitPushAfterCommitError {
                    return (true, error.localizedDescription)
                } catch {
                    return (false, error.localizedDescription)
                }
            }()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                if outcome.committed { onSuccess() }
                if let failure = outcome.failure { self.errorMessage = failure }
                self.refresh()
            }
        }
    }

    func commit(message: String, includeUnstaged: Bool, onSuccess: @escaping @MainActor () -> Void) {
        perform({ try $0.commit(message: message, includeUnstaged: includeUnstaged) }, onSuccess: onSuccess)
    }

    func push() {
        let branch = summary?.branch, hasUpstream = summary?.upstream != nil && summary?.upstreamGone != true
        perform { try $0.push(branch: branch, hasUpstream: hasUpstream) }
    }

    func pull() { perform { try $0.pull() } }

    func addComment(path: String, row: GitDiffRow, text: String) {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let side: DiffComment.Side, line: Int?
        switch row.kind {
        case .added: (side, line) = (.added, row.newLine)
        case .removed: (side, line) = (.removed, row.oldLine)
        case .context: (side, line) = (.context, row.newLine)
        default: return
        }
        guard !note.isEmpty, let line else { return }
        comments.append(DiffComment(path: path, line: line, side: side, snippet: row.text, text: note))
    }

    func removeComment(_ id: UUID) { comments.removeAll { $0.id == id } }
    func clearComments() { comments = [] }

    enum HunkAction { case stage, unstage, revert }

    /// Applies one hunk of the diff on its own. The patch is checked against the index or work tree by git, so a
    /// hunk that no longer fits (the file changed meanwhile) fails with git's message instead of corrupting anything.
    func applyHunk(_ action: HunkAction, patch: String) {
        perform { repo in
            switch action {
            case .stage: try repo.applyPatch(patch, cached: true, reverse: false)
            case .unstage: try repo.applyPatch(patch, cached: true, reverse: true)
            case .revert: try repo.applyPatch(patch, cached: false, reverse: true)
            }
        }
    }

    func switchBranch(_ name: String) { perform { try $0.switchBranch(name) } }
    func createBranch(_ name: String) { perform { try $0.createBranch(name) } }
    func deleteBranch(_ name: String) { perform { try $0.deleteBranch(name) } }

    // MARK: Diff

    func loadDiff(_ target: DiffTarget) async -> Result<GitDiff, Error> {
        guard let repo = repository else { return .failure(GitError("Not a Git repository")) }
        let untracked = !target.staged && (summary?.files.first { $0.path == target.path }?.isUntracked ?? false)
        return await Task.detached {
            Result { try repo.diff(path: target.path, staged: target.staged, untracked: untracked) }
        }.value
    }
}
