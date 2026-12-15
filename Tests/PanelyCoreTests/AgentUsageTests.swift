import XCTest
@testable import PanelyCore

final class AgentUsageTests: XCTestCase {
    func testDetectsAgentsFromExecutables() {
        XCTAssertEqual(AgentKind.detect(executablePath: "/Users/x/.local/share/claude/versions/2.1.296"), .claude)
        XCTAssertEqual(AgentKind.detect(executablePath: "/usr/local/bin/claude"), .claude)
        XCTAssertEqual(AgentKind.detect(executablePath: "/x/@openai/codex-darwin-arm64/vendor/bin/codex"), .codex)
        XCTAssertEqual(AgentKind.detect(executablePath: "/opt/node/bin/node",
                                        arguments: ["node", "/lib/node_modules/@anthropic-ai/claude-code/cli.js"]), .claude)
        XCTAssertEqual(AgentKind.detect(executablePath: "/opt/node/bin/node",
                                        arguments: ["node", "/lib/node_modules/@openai/codex/bin/codex.js"]), .codex)
        XCTAssertNil(AgentKind.detect(executablePath: "/bin/zsh"))
        XCTAssertNil(AgentKind.detect(executablePath: "/opt/node/bin/node", arguments: ["node", "server.js"]))
    }

    func testParsesCodexTokenCountLine() throws {
        let line = #"{"timestamp":"2026-10-13T23:18:01.462Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":1.0,"window_minutes":300,"resets_at":1791951358},"secondary":{"used_percent":8.0,"window_minutes":10080,"resets_at":1792501142},"plan_type":"plus"}}}"#
        let usage = try XCTUnwrap(AgentUsageParser.codex(line: line))
        XCTAssertEqual(usage.agent, .codex)
        XCTAssertEqual(usage.plan, "plus")
        XCTAssertEqual(usage.windows.map(\.label), ["5h", "Week"])
        XCTAssertEqual(usage.windows.map(\.usedPercent), [1, 8])
        XCTAssertEqual(usage.windows[0].resetsAt, Date(timeIntervalSince1970: 1791951358))
    }

    func testCodexLineWithoutLimitsIsIgnored() {
        XCTAssertNil(AgentUsageParser.codex(line: #"{"payload":{"type":"token_count","rate_limits":null}}"#))
        XCTAssertNil(AgentUsageParser.codex(line: "not json"))
    }

    func testParsesClaudeGetUsage() throws {
        let json = #"{"subscription_type":"pro","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":2,"resets_at":"2026-10-14T04:39:59.902148+00:00"},"seven_day":{"utilization":64,"resets_at":"2026-10-15T04:59:59+00:00"},"seven_day_opus":null}}"#
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let usage = try XCTUnwrap(AgentUsageParser.claude(object))
        XCTAssertEqual(usage.agent, .claude)
        XCTAssertEqual(usage.plan, "pro")
        XCTAssertEqual(usage.windows.map(\.label), ["5h", "Week"])
        XCTAssertEqual(usage.windows.map(\.usedPercent), [2, 64])
        XCTAssertNotNil(usage.windows[0].resetsAt)
        XCTAssertNotNil(usage.windows[1].resetsAt)
    }

    func testClaudeWithoutRateLimitsIsNil() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"rate_limits_available":false,"rate_limits":{}}"#.utf8)) as? [String: Any])
        XCTAssertNil(AgentUsageParser.claude(object))
    }

    func testWindowResetsOncePassed() {
        let now = Date()
        let past = UsageWindow(label: "5h", usedPercent: 80, resetsAt: now.addingTimeInterval(-5))
        XCTAssertEqual(past.used(at: now), 0)
        XCTAssertEqual(past.remaining(at: now), 100)
        XCTAssertNil(past.resetText(at: now))
        let future = UsageWindow(label: "5h", usedPercent: 80, resetsAt: now.addingTimeInterval(3 * 3600 + 12 * 60 + 5))
        XCTAssertEqual(future.remaining(at: now), 20)
        XCTAssertEqual(future.resetText(at: now), "3h 12m")
        XCTAssertEqual(UsageWindow(label: "Week", usedPercent: 1, resetsAt: now.addingTimeInterval(2 * 86400 + 4 * 3600 + 30)).resetText(at: now), "2d 4h")
    }

    func testCodexReaderTakesNewestReadingFromSessionFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)/2026/10/14")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()) }
        func line(_ used: Int) -> String {
            #"{"payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used).0,"window_minutes":300,"resets_at":4102444800}}}}"#
        }
        let file = dir.appendingPathComponent("rollout-a.jsonl")
        try ([line(10), #"{"payload":{"type":"other"}}"#, line(25), #"{"payload":{"type":"token_count","rate_limits":null}}"#]
            .joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let root = dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(CodexUsageReader.latest(sessionsDirectory: root)?.windows.first?.usedPercent, 25)
        XCTAssertNil(CodexUsageReader.latest(sessionsDirectory: root.appendingPathComponent("missing")))
    }

    func testProbeFindsAgentBelowAShell() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("codex")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: fake)
        // A copied system binary needs a fresh signature to run on Apple silicon.
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-f", "-s", "-", fake.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "\(fake.path) 4; true"]
        try shell.run()
        defer { shell.terminate() }
        var found: AgentProbe.Found?
        for _ in 0..<40 where found == nil {
            found = AgentProbe.find(under: shell.processIdentifier)
            if found == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        XCTAssertEqual(found?.kind, .codex)
        XCTAssertEqual(found?.executable.lastPathComponent, "codex")
    }

    func testForegroundCommandSeesWorkButNotIdleShell() throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep 3; true"]
        try shell.run()
        defer { shell.terminate() }
        var command: String?
        for _ in 0..<40 where command == nil {
            command = AgentProbe.foregroundCommand(under: shell.processIdentifier)
            if command == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        XCTAssertEqual(command, "sleep")
        let idle = Process()
        idle.executableURL = URL(fileURLWithPath: "/bin/sh")
        idle.arguments = ["-c", "read x"]
        idle.standardInput = Pipe()
        try idle.run()
        defer { idle.terminate() }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertNil(AgentProbe.foregroundCommand(under: idle.processIdentifier))
    }

    /// Talks to the real `claude` program; run with PANELY_LIVE_USAGE=1.
    func testLiveClaudeUsage() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PANELY_LIVE_USAGE"] == "1")
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude")
        let usage = try XCTUnwrap(ClaudeUsageClient.fetch(executable: path))
        XCTAssertFalse(usage.windows.isEmpty)
        print("LIVE claude:", usage)
    }
}
