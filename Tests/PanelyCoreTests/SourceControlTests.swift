import XCTest
@testable import PanelyCore

final class SourceControlTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        directories = []
    }

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panely-sc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directories.append(dir)
        return dir
    }

    private func makeRepo() throws -> GitRepository {
        let dir = try makeDirectory()
        try GitRunner.run(["init", "-q", "-b", "main"], at: dir.path)
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
            try GitRunner.run(["config", k, v], at: dir.path)
        }
        return GitRepository(path: try XCTUnwrap(GitRepository.locate(dir.path)).root)
    }

    private func commit(_ repo: GitRepository, _ file: String, _ message: String) throws {
        try file.write(toFile: repo.path + "/" + file, atomically: true, encoding: .utf8)
        try repo.commit(message: message, includeUnstaged: true)
    }

    private func change(_ path: String) -> GitFileChange { GitFileChange(path: path, index: " ", workTree: "M") }

    // MARK: Parsing and tree

    func testLogParsing() {
        let record = { (h: String, s: String) in "\(h)\u{1f}\(h.prefix(7))\u{1f}Ada\u{1f}1700000000\u{1f}\(s)\u{1e}" }
        let data = Data(("\n" + record("a" + String(repeating: "1", count: 39), "Fix: a\u{1f}b") + "\n" + record("b" + String(repeating: "2", count: 39), "Second")).utf8)
        let commits = GitLogParser.parse(data)
        XCTAssertEqual(commits.map(\.subject), ["Fix: a\u{1f}b", "Second"])
        XCTAssertEqual(commits[0].hash.count, 40)
        XCTAssertEqual(commits[1].author, "Ada")
        XCTAssertEqual(commits[1].date, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(GitLogParser.parse(Data()).isEmpty)
    }

    func testTreeOrdersFoldersFirstAndNests() {
        let files = ["z.txt", "src/b.rs", "src/a.rs", "src/model/m.rs", "Docs/x.md"].map(change)
        let rows = GitChangeTree.rows(for: files, prefix: "u:", collapsed: [])
        XCTAssertEqual(rows.map(\.name), ["Docs", "x.md", "src", "model", "m.rs", "a.rs", "b.rs", "z.txt"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 0, 1, 2, 1, 1, 0])
        XCTAssertEqual(rows.first?.id, "u:dir:Docs/")
    }

    func testTreeCollapsedFolderHidesContents() {
        let files = ["src/a.rs", "src/model/m.rs", "top.txt"].map(change)
        let rows = GitChangeTree.rows(for: files, prefix: "s:", collapsed: ["s:dir:src/"])
        XCTAssertEqual(rows.map(\.name), ["src", "top.txt"])
        guard case .folder(let expanded) = rows[0].kind else { return XCTFail("expected a folder row") }
        XCTAssertFalse(expanded)
        // Collapsing the nested folder keeps its parent open.
        let nested = GitChangeTree.rows(for: files, prefix: "s:", collapsed: ["s:dir:src/model/"])
        XCTAssertEqual(nested.map(\.name), ["src", "model", "a.rs", "top.txt"])
    }

    // MARK: Repository

    func testLogListsCommitsNewestFirst() throws {
        let repo = try makeRepo()
        XCTAssertThrowsError(try repo.log()) // no commits yet
        try commit(repo, "a.txt", "first")
        try commit(repo, "b.txt", "second")
        let log = try repo.log(limit: 10)
        XCTAssertEqual(log.map(\.subject), ["second", "first"])
        XCTAssertEqual(log[0].author, "Test")
        XCTAssertEqual(try repo.log(limit: 1).count, 1)
    }

    func testPushPublishesBranchAndPullFastForwards() throws {
        let remote = try makeDirectory()
        try GitRunner.run(["init", "-q", "--bare", "-b", "main"], at: remote.path)
        let first = try makeRepo()
        try GitRunner.run(["remote", "add", "origin", remote.path], at: first.path)
        try commit(first, "a.txt", "one")

        XCTAssertThrowsError(try first.push(branch: nil, hasUpstream: false))
        try first.push(branch: "main", hasUpstream: false)
        XCTAssertEqual(try first.summary().upstream, "origin/main")

        // A second clone pushes a commit; the first one pulls it.
        let other = try makeDirectory()
        try GitRunner.run(["clone", "-q", remote.path, other.path], at: NSTemporaryDirectory())
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
            try GitRunner.run(["config", k, v], at: other.path)
        }
        let second = GitRepository(path: other.path)
        try commit(second, "b.txt", "two")
        try second.push(branch: "main", hasUpstream: true)

        try GitRunner.run(["fetch", "-q"], at: first.path)
        XCTAssertEqual(try first.summary().behind, 1)
        try first.pull()
        XCTAssertEqual(try first.log().map(\.subject), ["two", "one"])
        XCTAssertEqual(try first.summary().behind, 0)
    }

    // MARK: Remotes

    func testRemoteParsingPutsOriginFirstAndKeepsDottedNames() {
        let data = Data("""
        remote.upstream.url https://github.com/a/b.git
        remote.origin.url git@github.com:me/b.git
        remote.my.fork.url ssh://git@host/x.git
        remote.origin.pushurl git@elsewhere:me/b.git
        user.name Someone
        """.utf8)
        let remotes = GitRemoteParser.parse(data)
        XCTAssertEqual(remotes.map(\.name), ["origin", "my.fork", "upstream"])
        XCTAssertEqual(remotes[0].url, "git@github.com:me/b.git")
        XCTAssertTrue(GitRemoteParser.parse(Data()).isEmpty)
    }

    func testDisplayURLNeverShowsCredentials() {
        func shown(_ url: String) -> String { GitRemote(name: "o", url: url).displayURL }
        XCTAssertEqual(shown("https://ghp_SECRET@github.com/me/b.git"), "https://github.com/me/b.git")
        XCTAssertEqual(shown("https://me:p%40ss@github.com:8443/me/b.git"), "https://github.com:8443/me/b.git")
        XCTAssertEqual(shown("http://token:x-oauth-basic@host/path?a=b"), "http://host/path?a=b")
        XCTAssertEqual(shown("ssh://git:hunter2@host/me/b.git"), "ssh://git@host/me/b.git")
        XCTAssertEqual(shown("ssh://git@host/me/b.git"), "ssh://git@host/me/b.git")
        // Nothing to hide: addresses without a login, scp style, and local paths come back unchanged.
        XCTAssertEqual(shown("https://github.com/me/b.git"), "https://github.com/me/b.git")
        XCTAssertEqual(shown("git@github.com:me/b.git"), "git@github.com:me/b.git")
        XCTAssertEqual(shown("/srv/git/b.git"), "/srv/git/b.git")
        // An @ in the path is not a login.
        XCTAssertEqual(shown("https://host/me@work/b.git"), "https://host/me@work/b.git")
    }

    func testPushTargetFollowsUpstreamElseOrigin() {
        let origin = GitRemote(name: "origin", url: "a"), fork = GitRemote(name: "fork", url: "b"), nested = GitRemote(name: "fork/x", url: "c")
        XCTAssertEqual(GitRemote.pushTarget(upstream: "fork/main", among: [origin, fork])?.name, "fork")
        XCTAssertEqual(GitRemote.pushTarget(upstream: "origin/feature/x", among: [origin, fork])?.name, "origin")
        XCTAssertEqual(GitRemote.pushTarget(upstream: "fork/x/main", among: [origin, fork, nested])?.name, "fork/x", "longest name wins")
        XCTAssertEqual(GitRemote.pushTarget(upstream: nil, among: [fork, origin])?.name, "origin")
        XCTAssertNil(GitRemote.pushTarget(upstream: nil, among: [fork]), "an unpublished branch is pushed to origin only")
        XCTAssertNil(GitRemote.pushTarget(upstream: "gone/main", among: [origin]))
        XCTAssertNil(GitRemote.pushTarget(upstream: nil, among: []))
    }

    func testRemotesOfARealRepository() throws {
        let repo = try makeRepo()
        XCTAssertEqual(try repo.remotes(), [], "no remote is not an error")
        try GitRunner.run(["remote", "add", "origin", "https://ghp_SECRET@github.com/me/b.git"], at: repo.path)
        try GitRunner.run(["remote", "add", "backup", "/srv/backup.git"], at: repo.path)
        let remotes = try repo.remotes()
        XCTAssertEqual(remotes.map(\.name), ["origin", "backup"])
        XCTAssertEqual(remotes[0].displayURL, "https://github.com/me/b.git")
        XCTAssertFalse(remotes.map(\.displayURL).joined().contains("SECRET"))
    }

    // MARK: Hunks

    private let twoHunkDiff = """
    diff --git a/f.txt b/f.txt
    index 111..222 100644
    --- a/f.txt
    +++ b/f.txt
    @@ -1,3 +1,3 @@
     a
    -b
    +B
     c
    @@ -20,3 +20,4 @@ func x()
     t
    +u
     v
    \\ No newline at end of file

    """

    func testDiffKeepsHeaderAndHunksAndBuildsOneHunkPatch() {
        let diff = GitDiffParser.parse(twoHunkDiff)
        XCTAssertEqual(diff.header, ["diff --git a/f.txt b/f.txt", "index 111..222 100644", "--- a/f.txt", "+++ b/f.txt"])
        XCTAssertEqual(diff.hunks.map(\.header), ["@@ -1,3 +1,3 @@", "@@ -20,3 +20,4 @@ func x()"])
        XCTAssertEqual(diff.hunks[1].lines.last, "\\ No newline at end of file")
        XCTAssertEqual(diff.rows.compactMap(\.hunk).filter { $0 == 0 }.count, 5, "header row plus four lines")
        XCTAssertEqual(diff.rows.first { $0.kind == .added && $0.text == "u" }?.hunk, 1)
        XCTAssertTrue(diff.supportsHunkActions)
        XCTAssertEqual(diff.patch(forHunk: 1), """
        diff --git a/f.txt b/f.txt
        index 111..222 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -20,3 +20,4 @@ func x()
         t
        +u
         v
        \\ No newline at end of file

        """)
        XCTAssertNil(diff.patch(forHunk: 2))
    }

    func testHunkActionsAreOfferedOnlyForFilesModifiedInPlace() {
        func parse(_ extra: String) -> GitDiff {
            GitDiffParser.parse("diff --git a/n b/n\n\(extra)--- a/n\n+++ b/n\n@@ -1 +1 @@\n-a\n+b\n")
        }
        XCTAssertTrue(parse("index 1..2 100644\n").supportsHunkActions)
        XCTAssertFalse(parse("new file mode 100644\nindex 0..2\n").supportsHunkActions)
        XCTAssertFalse(parse("deleted file mode 100644\n").supportsHunkActions)
        XCTAssertFalse(parse("similarity index 90%\nrename from o\nrename to n\n").supportsHunkActions)
        XCTAssertFalse(GitDiffParser.parse(twoHunkDiff, truncated: true).supportsHunkActions)
        XCTAssertFalse(GitDiffParser.parse("").supportsHunkActions)
    }

    private func numbered(_ edits: [Int: String] = [:]) -> String {
        (1...40).map { edits[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    func testStageUnstageAndRevertSingleHunksOfARealFile() throws {
        let repo = try makeRepo()
        let file = repo.path + "/f.txt"
        try numbered().write(toFile: file, atomically: true, encoding: .utf8)
        try repo.commit(message: "base", includeUnstaged: true)
        try numbered([3: "THREE", 38: "THIRTY-EIGHT"]).write(toFile: file, atomically: true, encoding: .utf8)

        var diff = try repo.diff(path: "f.txt", staged: false, untracked: false)
        XCTAssertEqual(diff.hunks.count, 2, "two edits far apart are two hunks")

        // Stage only the first hunk: the index has THREE, the work tree still differs by the second edit.
        try repo.applyPatch(try XCTUnwrap(diff.patch(forHunk: 0)), cached: true, reverse: false)
        let staged = try repo.diff(path: "f.txt", staged: true, untracked: false)
        XCTAssertEqual(staged.hunks.count, 1)
        XCTAssertTrue(staged.rows.contains { $0.kind == .added && $0.text == "THREE" })
        XCTAssertFalse(staged.rows.contains { $0.text == "THIRTY-EIGHT" })
        diff = try repo.diff(path: "f.txt", staged: false, untracked: false)
        XCTAssertEqual(diff.hunks.count, 1)
        XCTAssertTrue(diff.rows.contains { $0.kind == .added && $0.text == "THIRTY-EIGHT" })
        let status = try repo.summary().files.first { $0.path == "f.txt" }
        XCTAssertEqual(status?.isStaged, true)
        XCTAssertEqual(status?.hasUnstaged, true)

        // Unstage it again.
        try repo.applyPatch(try XCTUnwrap(staged.patch(forHunk: 0)), cached: true, reverse: true)
        XCTAssertTrue(try repo.diff(path: "f.txt", staged: true, untracked: false).hunks.isEmpty)
        XCTAssertEqual(try repo.diff(path: "f.txt", staged: false, untracked: false).hunks.count, 2)

        // Revert just the second hunk: that edit is gone from the file, the first stays.
        let all = try repo.diff(path: "f.txt", staged: false, untracked: false)
        try repo.applyPatch(try XCTUnwrap(all.patch(forHunk: 1)), cached: false, reverse: true)
        let content = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(content.contains("THREE"))
        XCTAssertTrue(content.contains("line 38"))
        XCTAssertFalse(content.contains("THIRTY-EIGHT"))
    }

    func testApplyingAStalePatchFailsWithoutChangingAnything() throws {
        let repo = try makeRepo()
        let file = repo.path + "/f.txt"
        try numbered().write(toFile: file, atomically: true, encoding: .utf8)
        try repo.commit(message: "base", includeUnstaged: true)
        try numbered([3: "THREE"]).write(toFile: file, atomically: true, encoding: .utf8)
        let patch = try XCTUnwrap(try repo.diff(path: "f.txt", staged: false, untracked: false).patch(forHunk: 0))
        // The index moves on (another tool staged a different edit of that line); the patch no longer fits it.
        try numbered([3: "OTHER"]).write(toFile: file, atomically: true, encoding: .utf8)
        try repo.stage(["f.txt"])
        try numbered([3: "THREE"]).write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try repo.applyPatch(patch, cached: true, reverse: false))
        let staged = try repo.diff(path: "f.txt", staged: true, untracked: false)
        XCTAssertTrue(staged.rows.contains { $0.kind == .added && $0.text == "OTHER" }, "the index must be left as it was")
        XCTAssertFalse(staged.rows.contains { $0.text == "THREE" })
    }

    func testCommitAndPushKeepsTheCommitWhenThePushFails() throws {
        let repo = try makeRepo()
        try GitRunner.run(["remote", "add", "origin", repo.path + "/nowhere.git"], at: repo.path)
        try "x\n".write(toFile: repo.path + "/a.txt", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try repo.commitAndPush(message: "work", includeUnstaged: true, branch: "main", hasUpstream: false)) {
            let error = try? XCTUnwrap($0 as? GitPushAfterCommitError)
            XCTAssertEqual(error?.hash.isEmpty, false)
            XCTAssertTrue($0.localizedDescription.hasPrefix("Committed "))
            XCTAssertTrue($0.localizedDescription.contains("push failed"))
        }
        XCTAssertEqual(try repo.log().map(\.subject), ["work"], "the commit itself must not be lost")
    }

    // MARK: Checkboxes

    private func file(_ index: Character, _ workTree: Character, _ path: String = "a.txt") -> GitFileChange {
        GitFileChange(path: path, index: index, workTree: workTree)
    }

    func testSelectionStatesOfFilesAndSets() {
        let staged = file("M", " "), both = file("M", "M"), plain = file(" ", "M"), new = file("?", "?"), conflict = file("U", "U")
        XCTAssertEqual(GitChangeSelection.of([staged]), .all)
        XCTAssertEqual(GitChangeSelection.of([both]), .partial, "staged plus further edits is only partly selected")
        XCTAssertEqual(GitChangeSelection.of([plain]), .none)
        XCTAssertEqual(GitChangeSelection.of([new]), .none)
        XCTAssertEqual(GitChangeSelection.of([conflict]), .none)
        XCTAssertEqual(GitChangeSelection.of([staged, staged]), .all)
        XCTAssertEqual(GitChangeSelection.of([staged, plain]), .partial)
        XCTAssertEqual(GitChangeSelection.of([plain, new]), .none)
        XCTAssertEqual(GitChangeSelection.of([staged, conflict]), .partial)
        XCTAssertEqual(GitChangeSelection.of([]), .none)
        XCTAssertEqual(GitChangeSelection.of([file("A", " ")]), .all)
        XCTAssertEqual(GitChangeSelection.of([file("D", " ")]), .all)
    }

    func testFolderRowsCarryEveryFileInsideThem() {
        let files = [file("M", " ", "src/a.rs"), file(" ", "M", "src/model/m.rs"), file("?", "?", "src/model/deep/z.rs"), file(" ", "M", "top.txt")]
        let rows = GitChangeTree.rows(for: files, prefix: "c:", collapsed: [])
        let src = rows.first { $0.id == "c:dir:src/" }
        XCTAssertEqual(Set(src?.files.map(\.path) ?? []), ["src/a.rs", "src/model/m.rs", "src/model/deep/z.rs"])
        XCTAssertEqual(Set(rows.first { $0.id == "c:dir:src/model/" }?.files.map(\.path) ?? []), ["src/model/m.rs", "src/model/deep/z.rs"])
        XCTAssertEqual(rows.first { $0.id == "c:file:top.txt" }?.files.map(\.path), ["top.txt"])
        XCTAssertEqual(GitChangeSelection.of(src?.files ?? []), .partial)
        // Collapsing a folder keeps its row (and its files) so the checkbox still works.
        let collapsed = GitChangeTree.rows(for: files, prefix: "c:", collapsed: ["c:dir:src/"])
        XCTAssertEqual(collapsed.first { $0.id == "c:dir:src/" }?.files.count, 3)
        XCTAssertEqual(collapsed.count, 2)
    }
}

final class ReviewPromptTests: XCTestCase {
    private func comment(_ path: String, _ line: Int, _ side: DiffComment.Side = .added, _ snippet: String = "", _ text: String) -> DiffComment {
        DiffComment(path: path, line: line, side: side, snippet: snippet, text: text)
    }

    func testPromptListsCommentsByFileAndLine() {
        let prompt = ReviewPrompt.text(for: [
            comment("Sources/B.swift", 5, .added, "  let b = 2  ", "Name this better."),
            comment("Sources/A.swift", 42, .added, "let a = 1", "Why not a constant?"),
            comment("Sources/A.swift", 9, .removed, "old()", "Was this needed?"),
        ])
        XCTAssertEqual(prompt, """
        Please address these review comments on my uncommitted changes:

        1. Sources/A.swift (removed line 9) — `old()`
           Was this needed?

        2. Sources/A.swift:42 — `let a = 1`
           Why not a constant?

        3. Sources/B.swift:5 — `let b = 2`
           Name this better.
        """)
    }

    func testMultiLineNotesAreIndentedAndSnippetsMadeSafe() {
        let long = String(repeating: "x", count: 150)
        let prompt = ReviewPrompt.text(for: [comment("f.swift", 1, .context, "a `b` c", "First line\nsecond line\n\nlast")])
        XCTAssertTrue(prompt.contains("1. f.swift:1 — `a 'b' c`"))
        XCTAssertTrue(prompt.contains("   First line\n   second line\n   \n   last"))
        XCTAssertEqual(ReviewPrompt.shortened(long).count, 101)
        XCTAssertTrue(ReviewPrompt.shortened(long).hasSuffix("…"))
        XCTAssertFalse(ReviewPrompt.text(for: [comment("f", 1, .added, "", "n")]).contains("—"), "no snippet, no dash")
    }

    func testNoCommentsGiveNoPrompt() {
        XCTAssertEqual(ReviewPrompt.text(for: []), "")
    }

    func testSameLineKeepsTheOrderTheCommentsWereWritten() {
        let prompt = ReviewPrompt.text(for: [comment("f", 3, .added, "", "first"), comment("f", 3, .added, "", "second")])
        XCTAssertLessThan(try XCTUnwrap(prompt.range(of: "first")?.lowerBound), try XCTUnwrap(prompt.range(of: "second")?.lowerBound))
    }
}
