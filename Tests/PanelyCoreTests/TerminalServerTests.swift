import XCTest
@testable import PanelyCore

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var events: [TerminalSessionClient.Event] = []
    private(set) var liveSeen = false
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    func add(_ event: TerminalSessionClient.Event) {
        lock.lock(); defer { lock.unlock() }
        events.append(event)
        if case .output(let d) = event { data.append(d) }
        if case .live = event { liveSeen = true }
    }
    var exitCode: Int32? {
        lock.lock(); defer { lock.unlock() }
        for case .exited(let c) in events { return c }
        return nil
    }
    var opened: (pid: Int32, created: Bool)? {
        lock.lock(); defer { lock.unlock() }
        for case .opened(let p, let c) in events { return (p, c) }
        return nil
    }
}

final class TerminalFrameTests: XCTestCase {
    func testFramesSurviveSplitReads() {
        var bytes = Data()
        bytes.append(TerminalFrame.encode(.input, Data("abc".utf8)))
        bytes.append(TerminalFrame.encode(.resize, TerminalFrame.resizePayload(cols: 120, rows: 40)))
        var parser = TerminalFrameParser()
        var frames: [(type: TerminalFrameType, payload: Data)] = []
        for byte in bytes { frames += parser.append(Data([byte])) }
        XCTAssertEqual(frames.map(\.type), [.input, .resize])
        XCTAssertEqual(String(decoding: frames[0].payload, as: UTF8.self), "abc")
        let size = TerminalFrame.parseResize(frames[1].payload)
        XCTAssertEqual(size?.cols, 120)
        XCTAssertEqual(size?.rows, 40)
    }

    func testOversizedFrameMarksStreamCorrupt() {
        var parser = TerminalFrameParser()
        _ = parser.append(Data([2, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertTrue(parser.isCorrupt)
    }
}

final class TerminalServerTests: XCTestCase {
    private var server: TerminalServer!
    private var path = ""
    private let env = ["PATH=/usr/bin:/bin", "TERM=dumb", "HOME=/tmp"]

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "mx-\(UUID().uuidString.prefix(8)).sock"
        server = TerminalServer(socketPath: path)
        try server.start()
    }

    override func tearDown() {
        server.stop()
        try? FileManager.default.removeItem(atPath: path)
    }

    private func attach(_ id: String, collector: Collector) throws -> TerminalSessionClient {
        let client = try XCTUnwrap(TerminalSessionClient(socketPath: path))
        client.open(OpenRequest(id: id, cwd: "/tmp", shell: "/bin/sh", cols: 100, rows: 30, environment: env)) {
            collector.add($0)
        }
        return client
    }

    private func wait(_ what: String, timeout: TimeInterval = 5, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    func testSessionSurvivesDetachAndReplays() throws {
        let first = Collector()
        let client = try attach("one", collector: first)
        wait("open") { first.opened != nil }
        let pid = try XCTUnwrap(first.opened).pid
        XCTAssertTrue(try XCTUnwrap(first.opened).created)

        client.sendInput(Array("echo hello-$((1+2))\n".utf8))
        wait("output") { first.text.contains("hello-3") }
        client.close()

        // The shell is still there; a new connection gets the history and the same process.
        XCTAssertEqual(TerminalControl.sessions(socketPath: path)?.map(\.id), ["one"])
        let second = Collector()
        let again = try attach("one", collector: second)
        wait("reattach") { second.opened != nil }
        XCTAssertFalse(try XCTUnwrap(second.opened).created)
        XCTAssertEqual(try XCTUnwrap(second.opened).pid, pid)
        wait("replay") { second.text.contains("hello-3") }
        wait("live marker") { second.liveSeen }

        again.sendInput(Array("exit 7\n".utf8))
        wait("exit") { second.exitCode != nil }
        XCTAssertEqual(second.exitCode, 7)
        XCTAssertEqual(TerminalControl.sessions(socketPath: path)?.count, 0)
    }

    func testShellHasControllingTerminalAndSize() throws {
        let c = Collector()
        let client = try attach("tty", collector: c)
        wait("open") { c.opened != nil }
        client.sendInput(Array("echo T=$(ps -o tty= -p $$) S=$(stty size)\n".utf8))
        wait("answer") { c.text.contains("S=30 100") }
        XCTAssertTrue(c.text.contains("T=ttys"), c.text)
        client.resize(cols: 60, rows: 20)
        client.sendInput(Array("echo R=$(stty size)\n".utf8))
        wait("resize") { c.text.contains("R=20 60") }
    }

    func testZshKeepsItsControllingTerminal() throws {
        let c = Collector()
        let client = try XCTUnwrap(TerminalSessionClient(socketPath: path))
        client.open(OpenRequest(id: "zsh", cwd: "/tmp", shell: "/bin/zsh", cols: 80, rows: 24,
                                environment: env + ["ZDOTDIR=/tmp"])) { c.add($0) }
        wait("open") { c.opened != nil }
        Thread.sleep(forTimeInterval: 0.5)
        client.sendInput(Array("echo Z=$(ps -o tty= -p $$)\n".utf8))
        wait("answer") { c.text.range(of: #"Z=(ttys\d+|\?\?)"#, options: .regularExpression) != nil }
        XCTAssertTrue(c.text.contains("Z=ttys"), c.text)
        client.endSession()
    }

    func testEndSessionByIDAndKill() throws {
        let a = Collector(), b = Collector()
        let clientA = try attach("a", collector: a)
        defer { clientA.close() }
        let clientB = try attach("b", collector: b)
        wait("both open") { a.opened != nil && b.opened != nil }
        TerminalControl.end(sessionIDs: ["a"], socketPath: path)
        wait("a ends") { a.exitCode != nil }
        XCTAssertEqual(TerminalControl.sessions(socketPath: path)?.map(\.id), ["b"])
        clientB.endSession()
        wait("b ends") { b.exitCode != nil }
    }

    func testServerAnswersAccessProbe() {
        // The answer depends on this machine's privacy settings; it only has to arrive and match a local probe.
        XCTAssertEqual(TerminalControl.accessReport(socketPath: path), AccessReport.probe())
    }

    func testAccessProbeReportsUnreadableFolders() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let report = AccessReport.probe(home: home.path)
        XCTAssertEqual(report, AccessReport(documents: true, desktop: false, downloads: false))
        XCTAssertFalse(report.allGranted)
    }

    func testServerReportsItsBuild() {
        XCTAssertEqual(TerminalControl.serverBuild(socketPath: path)?.executable, ServerBuild.current().executable)
    }

    func testOutdatedDetection() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("srv-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let mtime = try XCTUnwrap(ServerBuild.modificationTime(of: file.path))
        XCTAssertFalse(ServerBuild(executable: file.path, modified: mtime).isOutdated(comparedTo: file.path))
        XCTAssertTrue(ServerBuild(executable: file.path, modified: mtime - 60).isOutdated(comparedTo: file.path), "binary rebuilt since start")
        XCTAssertTrue(ServerBuild(executable: "/elsewhere/server", modified: mtime).isOutdated(comparedTo: file.path), "different location")
        XCTAssertTrue(ServerBuild(executable: file.path, modified: mtime, protocolVersion: 0).isOutdated(comparedTo: file.path))
    }

    func testSecondServerOnSameSocketIsRefused() {
        let other = TerminalServer(socketPath: path)
        XCTAssertThrowsError(try other.start()) { XCTAssertEqual($0 as? TerminalServerError, .alreadyRunning) }
    }

    func testBadShellReportsFailure() throws {
        let c = Collector()
        let client = try XCTUnwrap(TerminalSessionClient(socketPath: path))
        let failed = expectation(description: "failed")
        client.open(OpenRequest(id: "x", cwd: "/tmp", shell: "/nonexistent/shell", cols: 80, rows: 24)) {
            c.add($0)
            if case .failed = $0 { failed.fulfill() }
        }
        wait(for: [failed], timeout: 5)
        XCTAssertEqual(TerminalControl.sessions(socketPath: path)?.count, 0)
    }
}
