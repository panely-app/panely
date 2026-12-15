import XCTest
@testable import PanelyCore

final class GitParsingTests: XCTestCase {
    private func data(_ entries: [String]) -> Data {
        Data(entries.joined(separator: "\0").utf8) + Data([0])
    }

    func testStatusParsing() {
        let s = GitStatusParser.parse(data([
            "## main...origin/main [ahead 2, behind 1]",
            " M a.txt", "A  b.txt", "R  new.txt", "old.txt", "?? c file.txt", "UU d.txt", "MM e.txt",
        ]))
        XCTAssertEqual(s.branch, "main")
        XCTAssertEqual(s.upstream, "origin/main")
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 1)
        XCTAssertEqual(s.files.map(\.path), ["a.txt", "b.txt", "new.txt", "c file.txt", "d.txt", "e.txt"])
        XCTAssertEqual(s.files[2].originalPath, "old.txt")
        XCTAssertEqual(s.files[2].paths, ["new.txt", "old.txt"])
        XCTAssertTrue(s.files[3].isUntracked)
        XCTAssertTrue(s.files[4].isConflicted)
        XCTAssertEqual(s.staged.map(\.path), ["b.txt", "new.txt", "e.txt"])
        XCTAssertEqual(s.unstaged.map(\.path), ["a.txt", "c file.txt", "d.txt", "e.txt"])
        XCTAssertEqual(s.changeCount, 6)
    }

    func testHeaders() {
        func header(_ h: String) -> GitSummary { GitStatusParser.parse(Data(("## " + h).utf8)) }
        XCTAssertEqual(header("main").branch, "main")
        XCTAssertNil(header("main").upstream)
        XCTAssertEqual(header("No commits yet on trunk").branch, "trunk")
        XCTAssertFalse(header("No commits yet on trunk").hasCommits)
        XCTAssertNil(header("HEAD (no branch)").branch)
        XCTAssertTrue(header("dev...origin/dev [gone]").upstreamGone)
        XCTAssertEqual(header("dev...origin/dev [behind 3]").behind, 3)
        XCTAssertEqual(header("feature/x...origin/feature/x [ahead 1]").branch, "feature/x")
    }

    func testNumstat() {
        let d = Data("3\t1\ta.txt\0-\t-\timg.png\0".utf8)
        let stats = GitNumstatParser.parse(d)
        XCTAssertEqual(stats["a.txt"], GitLineStats(additions: 3, deletions: 1))
        XCTAssertEqual(stats["img.png"], GitLineStats(additions: nil, deletions: nil))
    }

    func testDiffParsing() {
        let text = """
        diff --git a/f.txt b/f.txt
        index 111..222 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -1,3 +1,4 @@ ctx
         one
        -two
        +TWO
        +extra
         three
        \\ No newline at end of file

        """
        let d = GitDiffParser.parse(text)
        XCTAssertEqual(d.additions, 2)
        XCTAssertEqual(d.deletions, 1)
        XCTAssertEqual(d.rows.map(\.kind), [.hunk, .context, .removed, .added, .added, .context, .note])
        XCTAssertEqual(d.rows[1].oldLine, 1); XCTAssertEqual(d.rows[1].newLine, 1)
        XCTAssertEqual(d.rows[2].oldLine, 2); XCTAssertNil(d.rows[2].newLine)
        XCTAssertEqual(d.rows[3].newLine, 2)
        XCTAssertEqual(d.rows[5].oldLine, 3); XCTAssertEqual(d.rows[5].newLine, 4)
        XCTAssertTrue(GitDiffParser.parse("Binary files a/x and b/x differ\n").binary)
    }

    func testWatcherRelevance() {
        let root = "/r", gitDir = "/r/.git"
        func rel(_ p: String) -> Bool { RepositoryWatcher.isRelevant(p, root: root, gitDir: gitDir) }
        XCTAssertTrue(rel("/r/src/a.swift"))
        XCTAssertTrue(rel("/r/.git/index"))
        XCTAssertTrue(rel("/r/.git/HEAD"))
        XCTAssertTrue(rel("/r/.git/refs/heads/main"))
        XCTAssertFalse(rel("/r/.git/index.lock"))
        XCTAssertFalse(rel("/r/.git/objects/ab/cdef"))
        XCTAssertFalse(rel("/r/.git/logs/HEAD"))
        XCTAssertFalse(rel("/r/.git"))
        XCTAssertFalse(rel("/elsewhere/a"))
        XCTAssertFalse(rel("/rx/a"))
    }
}

final class GitRepositoryTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        directories = []
    }

    private func makeRepo() throws -> GitRepository {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panely-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directories.append(dir)
        try GitRunner.run(["init", "-q", "-b", "main"], at: dir.path)
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
            try GitRunner.run(["config", k, v], at: dir.path)
        }
        let info = try XCTUnwrap(GitRepository.locate(dir.path))
        return GitRepository(path: info.root)
    }

    private func write(_ repo: GitRepository, _ name: String, _ content: String) throws {
        let url = URL(fileURLWithPath: repo.path).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ repo: GitRepository, _ name: String) -> String? {
        try? String(contentsOfFile: repo.path + "/" + name, encoding: .utf8)
    }

    func testLocateOutsideRepository() {
        XCTAssertNil(GitRepository.locate(FileManager.default.temporaryDirectory.path))
    }

    func testUntrackedSummaryHasLineCounts() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "one\ntwo\nthree\n")
        try write(repo, "dir/b.txt", "x")
        let s = try repo.summary()
        XCTAssertEqual(s.branch, "main")
        XCTAssertFalse(s.hasCommits)
        XCTAssertEqual(s.files.map(\.path).sorted(), ["a.txt", "dir/b.txt"])
        XCTAssertEqual(s.files.first { $0.path == "a.txt" }?.additions, 3)
        XCTAssertEqual(s.files.first { $0.path == "dir/b.txt" }?.additions, 1)
    }

    func testStageUnstageBeforeFirstCommit() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "hi\n")
        try repo.stage(["a.txt"])
        XCTAssertEqual(try repo.summary().staged.map(\.path), ["a.txt"])
        try repo.unstage(["a.txt"], hasCommits: false)
        let s = try repo.summary()
        XCTAssertTrue(s.staged.isEmpty)
        XCTAssertTrue(s.files.first?.isUntracked == true)
    }

    func testCommitFlowAndStats() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "one\ntwo\n")
        XCTAssertThrowsError(try repo.commit(message: "x", includeUnstaged: false)) // nothing staged
        XCTAssertThrowsError(try repo.commit(message: "  ", includeUnstaged: true)) // empty message
        let hash = try repo.commit(message: "first", includeUnstaged: true)
        XCTAssertFalse(hash.isEmpty)
        XCTAssertTrue(try repo.summary().files.isEmpty)
        XCTAssertTrue(try repo.summary().hasCommits)

        try write(repo, "a.txt", "one\nTWO\nthree\n")
        var s = try repo.summary()
        XCTAssertEqual(s.files.first?.additions, 2)
        XCTAssertEqual(s.files.first?.deletions, 1)
        XCTAssertTrue(s.staged.isEmpty)
        try repo.stage(["a.txt"])
        try repo.unstage(["a.txt"], hasCommits: true)
        s = try repo.summary()
        XCTAssertTrue(s.staged.isEmpty)
        XCTAssertEqual(s.unstaged.count, 1)

        // Only staged changes are committed unless asked otherwise.
        try write(repo, "b.txt", "b\n")
        try repo.stage(["a.txt"])
        try repo.commit(message: "second", includeUnstaged: false)
        s = try repo.summary()
        XCTAssertEqual(s.files.map(\.path), ["b.txt"])
    }

    func testDiff() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "one\ntwo\nthree\n")
        try repo.commit(message: "first", includeUnstaged: true)
        try write(repo, "a.txt", "one\nTWO\nthree\n")
        var d = try repo.diff(path: "a.txt", staged: false, untracked: false)
        XCTAssertEqual(d.additions, 1); XCTAssertEqual(d.deletions, 1)
        XCTAssertTrue(try repo.diff(path: "a.txt", staged: true, untracked: false).rows.isEmpty)
        try repo.stage(["a.txt"])
        d = try repo.diff(path: "a.txt", staged: true, untracked: false)
        XCTAssertEqual(d.additions, 1)

        try write(repo, "new.txt", "x\ny\n")
        d = try repo.diff(path: "new.txt", staged: false, untracked: true)
        XCTAssertEqual(d.additions, 2)
        XCTAssertEqual(d.rows.last?.text, "y")
    }

    func testDiscard() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "orig\n")
        try repo.commit(message: "first", includeUnstaged: true)

        try write(repo, "a.txt", "changed\n")
        try repo.stage(["a.txt"])
        try write(repo, "a.txt", "changed again\n")   // staged and unstaged
        try write(repo, "u.txt", "untracked\n")
        try write(repo, "added.txt", "new\n")
        try repo.stage(["added.txt"])

        for change in try repo.summary().files { try repo.discard(change) }
        XCTAssertEqual(read(repo, "a.txt"), "orig\n")
        XCTAssertNil(read(repo, "u.txt"))
        XCTAssertNil(read(repo, "added.txt"))
        XCTAssertTrue(try repo.summary().files.isEmpty)
    }

    func testDiscardRename() throws {
        let repo = try makeRepo()
        try write(repo, "old.txt", "content\n")
        try repo.commit(message: "first", includeUnstaged: true)
        try GitRunner.run(["mv", "old.txt", "new.txt"], at: repo.path)
        let change = try XCTUnwrap(repo.summary().files.first)
        XCTAssertEqual(change.originalPath, "old.txt")
        try repo.discard(change)
        XCTAssertEqual(read(repo, "old.txt"), "content\n")
        XCTAssertNil(read(repo, "new.txt"))
        XCTAssertTrue(try repo.summary().files.isEmpty)
    }

    func testBranches() throws {
        let repo = try makeRepo()
        try write(repo, "a.txt", "a\n")
        try repo.commit(message: "first", includeUnstaged: true)
        try repo.createBranch("feature/x")
        XCTAssertEqual(try repo.summary().branch, "feature/x")
        XCTAssertEqual(try repo.branches().map(\.name).sorted(), ["feature/x", "main"])
        XCTAssertEqual(try repo.branches().first { $0.isCurrent }?.name, "feature/x")
        XCTAssertThrowsError(try repo.createBranch("bad name"))
        XCTAssertThrowsError(try repo.createBranch("feature/x")) // exists
        XCTAssertThrowsError(try repo.deleteBranch("feature/x")) // current
        try repo.switchBranch("main")
        try repo.deleteBranch("feature/x")
        XCTAssertEqual(try repo.branches().map(\.name), ["main"])
    }

    func testRunnerRejectsFailureWithMessage() throws {
        let repo = try makeRepo()
        XCTAssertThrowsError(try repo.switchBranch("does-not-exist")) { error in
            XCTAssertFalse((error as? GitError)?.message.isEmpty ?? true)
        }
    }

    func testWatcherFiresOnWorkTreeChange() throws {
        let repo = try makeRepo()
        let info = try XCTUnwrap(GitRepository.locate(repo.path))
        let fired = expectation(description: "watcher fired")
        fired.assertForOverFulfill = false
        let watcher = RepositoryWatcher(info: info, latency: 0.2) { fired.fulfill() }
        XCTAssertNotNil(watcher)
        Thread.sleep(forTimeInterval: 0.5)
        try write(repo, "watched.txt", "x")
        wait(for: [fired], timeout: 8)
        watcher?.stop()
    }
}
