import XCTest
@testable import PanelyCore

final class SSHTests: XCTestCase {
    private var directories: [URL] = []
    private var savedExecutable = SSHCommand.executable

    override func setUp() { savedExecutable = SSHCommand.executable }

    override func tearDown() {
        SSHCommand.executable = savedExecutable
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        directories = []
    }

    private func makeDirectory(named name: String = "panely-ssh-\(UUID().uuidString)") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directories.append(dir)
        return dir
    }

    /// An `ssh` that skips its options and the host, then runs the command on this Mac: our stand-in for a server.
    private func installFakeSSH() throws -> URL {
        let dir = try makeDirectory()
        let script = dir.appendingPathComponent("ssh")
        try "#!/bin/sh\nwhile [ \"$1\" != \"--\" ]; do shift; done\nshift\nshift\nexec /bin/sh -c \"$1\"\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        SSHCommand.executable = script.path
        return dir
    }

    // MARK: Command lines

    func testHostValidation() {
        for good in ["web", "my-vps.example.com", "deploy@10.0.0.5", "host_1", "fe80::1"] { XCTAssertTrue(SSHCommand.isValidHost(good), good) }
        for bad in ["", "-oProxyCommand=evil", "a b", "host;rm", "host$(x)", "ho\nst", "héllo", String(repeating: "a", count: 300)] {
            XCTAssertFalse(SSHCommand.isValidHost(bad), bad)
        }
    }

    func testRemoteDirectoryQuoting() {
        XCTAssertEqual(SSHCommand.change(to: "/srv/app"), "cd '/srv/app'")
        XCTAssertEqual(SSHCommand.change(to: "~"), "cd ~")
        XCTAssertEqual(SSHCommand.change(to: "~/my apps/it's"), "cd ~/'my apps/it'\\''s'")
    }

    func testGitCommandAndInteractiveCommand() {
        XCTAssertEqual(
            SSHCommand.gitCommand(args: ["log", "--format=%H%x1f"], at: "~/app"),
            "cd ~/'app' && env LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 git --no-pager --literal-pathspecs 'log' '--format=%H%x1f'"
        )
        XCTAssertEqual(
            SSHCommand.interactiveCommand(host: "web", path: "/srv/app"),
            "ssh -t -o ServerAliveInterval=30 -- 'web' "
                + ShellQuote.quote("cd '/srv/app' && exec env PROMPT_COMMAND=\(ShellQuote.quote(SSHCommand.reportDirectory)) $SHELL -l")
        )
    }

    func testInteractiveCommandCanRunSomethingFirstAndKeepTheShell() {
        XCTAssertEqual(
            SSHCommand.interactiveCommand(host: "web", path: "~/app", run: "git pull && docker compose up -d --build"),
            "ssh -t -o ServerAliveInterval=30 -- 'web' "
                + ShellQuote.quote("cd ~/'app' && git pull && docker compose up -d --build; exec env PROMPT_COMMAND=\(ShellQuote.quote(SSHCommand.reportDirectory)) $SHELL -l")
        )
    }

    func testDeployDefaultsAreStableAndComplete() {
        XCTAssertEqual(DeployCommand.defaults.map(\.id), ["pull-rebuild", "status", "logs"])
        XCTAssertTrue(DeployCommand.defaults.allSatisfy { !$0.command.isEmpty })
        let saved = try? JSONDecoder().decode([DeployCommand].self, from: JSONEncoder().encode(DeployCommand.defaults))
        XCTAssertEqual(saved, DeployCommand.defaults)
    }

    func testOnlyPullAndRebuildAsksFirstAndOldSavedCommandsDoNot() throws {
        XCTAssertEqual(DeployCommand.defaults.filter(\.confirm).map(\.id), ["pull-rebuild"])
        let old = #"[{"id":"x","title":"T","command":"c","icon":"terminal"}]"#
        let loaded = try JSONDecoder().decode([DeployCommand].self, from: Data(old.utf8))
        XCTAssertEqual(loaded.first?.confirm, false)
    }

    func testBackgroundArgumentsEndOptionsBeforeHost() {
        let args = SSHCommand.backgroundArguments(host: "web", remoteCommand: "true")
        XCTAssertEqual(Array(args.suffix(3)), ["--", "web", "true"])
        XCTAssertTrue(args.contains("BatchMode=yes"))
        XCTAssertTrue(args.contains { $0.hasPrefix("ControlPath=/tmp/panely-ssh-") && $0.hasSuffix("/%C") })
    }

    func testRecognizesThisMacInDirectoryReports() {
        let names = ["Robins-MacBook-Pro.local", "robin"]
        XCTAssertTrue(SSHCommand.isThisMac(host: "robins-macbook-pro", localNames: names))
        XCTAssertTrue(SSHCommand.isThisMac(host: "ROBIN.local", localNames: names))
        XCTAssertTrue(SSHCommand.isThisMac(host: "localhost", localNames: names))
        XCTAssertTrue(SSHCommand.isThisMac(host: nil, localNames: names))
        XCTAssertTrue(SSHCommand.isThisMac(host: "", localNames: names))
        XCTAssertFalse(SSHCommand.isThisMac(host: "vps-frankfurt", localNames: names))
    }

    func testSSHConfigHosts() {
        let config = """
        # my servers
        Host web
            HostName 1.2.3.4
        Host staging prod # comments are ignored
        host=db
        Host *
            ServerAliveInterval 60
        Host *.internal !bad ?x
        Host "quoted"
        Host web
        Match host foo
        """
        XCTAssertEqual(SSHConfig.hosts(in: config), ["web", "staging", "prod", "db", "quoted"])
        XCTAssertTrue(SSHConfig.hosts(in: "").isEmpty)
    }

    // MARK: Git over (fake) ssh

    func testGitRunsThroughSSHInAFolderWithSpaces() throws {
        _ = try installFakeSSH()
        let repoDir = try makeDirectory(named: "remote repo \(UUID().uuidString)")
        try GitRunner.run(["init", "-q", "-b", "main"], at: repoDir.path)
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
            try GitRunner.run(["config", k, v], at: repoDir.path)
        }
        let info = try GitRepository.locateOrThrow(repoDir.path, host: "box")
        XCTAssertEqual(info.host, "box")
        XCTAssertEqual((info.root as NSString).lastPathComponent, repoDir.lastPathComponent)

        let repo = GitRepository(path: info.root, host: "box")
        try "one\ntwo\n".write(toFile: repoDir.path + "/a.txt", atomically: true, encoding: .utf8)
        var summary = try repo.summary()
        XCTAssertEqual(summary.files.map(\.path), ["a.txt"])
        XCTAssertNil(summary.files[0].additions, "untracked files are not read over ssh")
        try repo.commit(message: "first", includeUnstaged: true)
        try "one\ntwo\nthree\n".write(toFile: repoDir.path + "/a.txt", atomically: true, encoding: .utf8)
        summary = try repo.summary()
        XCTAssertEqual(summary.files.first?.additions, 1)
        XCTAssertEqual(try repo.log().map(\.subject), ["first"])
        XCTAssertEqual(try repo.branches().map(\.name), ["main"])
    }

    func testStagingAHunkOverSSHPassesThePatchThroughStdin() throws {
        _ = try installFakeSSH()
        let dir = try makeDirectory(named: "hunk repo \(UUID().uuidString)")
        try GitRunner.run(["init", "-q", "-b", "main"], at: dir.path)
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
            try GitRunner.run(["config", k, v], at: dir.path)
        }
        let base = (1...40).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try base.write(toFile: dir.path + "/f.txt", atomically: true, encoding: .utf8)
        let server = GitRepository(path: dir.path, host: "box")
        try server.commit(message: "base", includeUnstaged: true)
        try base.replacingOccurrences(of: "line 3\n", with: "THREE\n").replacingOccurrences(of: "line 38\n", with: "T38\n")
            .write(toFile: dir.path + "/f.txt", atomically: true, encoding: .utf8)

        let diff = try server.diff(path: "f.txt", staged: false, untracked: false)
        XCTAssertEqual(diff.hunks.count, 2)
        try server.applyPatch(try XCTUnwrap(diff.patch(forHunk: 1)), cached: true, reverse: false)
        let staged = try GitRepository(path: dir.path).diff(path: "f.txt", staged: true, untracked: false)
        XCTAssertEqual(staged.hunks.count, 1)
        XCTAssertTrue(staged.rows.contains { $0.text == "T38" })
        XCTAssertFalse(staged.rows.contains { $0.text == "THREE" })
    }

    func testFetchAndPullOverSSH() throws {
        _ = try installFakeSSH()
        let remote = try makeDirectory()
        try GitRunner.run(["init", "-q", "--bare", "-b", "main"], at: remote.path)
        func clone(_ name: String) throws -> GitRepository {
            let dir = try makeDirectory(named: name + UUID().uuidString)
            try GitRunner.run(["clone", "-q", remote.path, dir.path], at: NSTemporaryDirectory())
            for (k, v) in [("user.email", "t@example.com"), ("user.name", "Test"), ("commit.gpgsign", "false")] {
                try GitRunner.run(["config", k, v], at: dir.path)
            }
            return GitRepository(path: dir.path)
        }
        let developer = try clone("dev")
        try "x".write(toFile: developer.path + "/f.txt", atomically: true, encoding: .utf8)
        try developer.commit(message: "init", includeUnstaged: true)
        try developer.push(branch: "main", hasUpstream: false)

        let server = GitRepository(path: try clone("server").path, host: "box")
        try "y".write(toFile: developer.path + "/g.txt", atomically: true, encoding: .utf8)
        try developer.commit(message: "second", includeUnstaged: true)
        try developer.push(branch: "main", hasUpstream: true)

        XCTAssertEqual(try server.summary().behind, 0, "nothing fetched yet")
        try server.fetch()
        XCTAssertEqual(try server.summary().behind, 1)
        try server.pull()
        XCTAssertEqual(try server.log().map(\.subject), ["second", "init"])
        XCTAssertEqual(try server.summary().behind, 0)
    }

    func testInvalidHostIsRefusedBeforeRunningAnything() {
        XCTAssertThrowsError(try GitRunner.run(["status"], at: "/tmp", host: "-oProxyCommand=touch /tmp/pwned")) {
            XCTAssertTrue(($0 as? GitError)?.message.contains("not a valid SSH host") == true)
        }
    }

    func testUnreachableHostReportsSSHError() {
        SSHCommand.executable = "/usr/bin/false" // exits 1 with no output, like a failed connection
        XCTAssertThrowsError(try GitRepository.locateOrThrow("/srv/app", host: "down"))
        XCTAssertNil(GitRepository.locate("/srv/app", host: "down"))
    }
}

final class RemoteSessionTests: XCTestCase {
    func testSanitizingKeepsFoldersOfRemoteProjects() {
        let pane = UUID()
        func tab(_ cwd: String) -> TabSnapshot {
            TabSnapshot(title: "", customTitle: nil, color: nil, isPinned: false, root: .leaf(pane), focused: pane,
                        cwd: cwd, paneDirectories: [pane.uuidString: cwd])
        }
        let snapshot = SessionSnapshot(selectedProject: nil, projects: [
            ProjectSnapshot(path: "ssh://web/srv/app", selectedTab: 0, tabs: [tab("/srv/app/api")]),
        ])
        // The folder does not exist on this Mac, which must not matter for a project on a server.
        let clean = snapshot.sanitized(directoryExists: { _ in false }, fallbackDirectory: "/home")
        XCTAssertEqual(clean.projects[0].tabs[0].cwd, "/srv/app/api")
        XCTAssertEqual(clean.projects[0].tabs[0].paneDirectories[pane.uuidString], "/srv/app/api")
    }
}
