import XCTest
@testable import PanelyCore

final class SubagentTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        directories = []
    }

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panely-sub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directories.append(dir)
        return dir
    }

    // MARK: Fixtures (the shape Claude Code writes)

    private func line(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func user(_ time: String, cwd: String? = nil, results: [String] = []) -> String {
        var entry: [String: Any] = ["type": "user", "timestamp": time]
        if let cwd { entry["cwd"] = cwd }
        let content: Any = results.isEmpty ? "go" : results.map { ["type": "tool_result", "tool_use_id": $0] }
        entry["message"] = ["role": "user", "content": content]
        return line(entry)
    }

    private func assistant(_ time: String, id: String, out: Int, input: Int = 10, tools: [(String, String, [String: Any])] = []) -> String {
        let blocks: [[String: Any]] = tools.isEmpty
            ? [["type": "text", "text": "ok"]]
            : tools.map { ["type": "tool_use", "id": $0.0, "name": $0.1, "input": $0.2] }
        return line(["type": "assistant", "timestamp": time, "message": [
            "id": id, "model": "claude-haiku-5-5", "role": "assistant", "content": blocks,
            "usage": ["input_tokens": input, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 5, "output_tokens": out],
        ]])
    }

    private func write(_ dir: URL, id: String, meta: [String: Any], lines: [String]) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("agent-\(id).meta.json"))
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("agent-\(id).jsonl"), atomically: true, encoding: .utf8)
    }

    private func run(finished: Bool, idle: TimeInterval, tool: String? = nil) -> SubagentRun {
        let now = Date()
        return SubagentRun(
            id: "a", sessionId: "s", type: "Explore", summary: "", model: nil, isBackground: false, cwd: nil,
            startedAt: now.addingTimeInterval(-3600), lastActivity: now.addingTimeInterval(-idle), markedFinished: finished,
            outputTokens: 0, contextTokens: 0, currentTool: tool
        )
    }

    // MARK: Parsing

    func testMetaParsing() throws {
        let data = Data(#"{"agentType":"Explore","description":"Find it","requestShape":"background","model":"haiku","finished":true}"#.utf8)
        let meta = try XCTUnwrap(SubagentParser.parseMeta(data))
        XCTAssertEqual(meta, .init(type: "Explore", summary: "Find it", model: "haiku", isBackground: true, finished: true))
        // Still running: no `finished`; missing fields fall back.
        let running = try XCTUnwrap(SubagentParser.parseMeta(Data(#"{"agentType":"Plan"}"#.utf8)))
        XCTAssertFalse(running.finished)
        XCTAssertFalse(running.isBackground)
        XCTAssertNil(SubagentParser.parseMeta(Data("not json".utf8)))
    }

    func testTranscriptTotalsTokensOncePerMessageAndFindsPendingTool() {
        let text = [
            user("2026-10-18T15:20:00.000Z", cwd: "/work/app"),
            assistant("2026-10-18T15:20:01.000Z", id: "m1", out: 30, tools: [("t1", "Read", ["file_path": "/a/b/Git.swift"])]),
            assistant("2026-10-18T15:20:01.500Z", id: "m1", out: 30), // same message again
            user("2026-10-18T15:20:02.000Z", results: ["t1"]),
            assistant("2026-10-18T15:20:03.000Z", id: "m2", out: 12, input: 40, tools: [("t2", "Bash", ["command": "swift build"])]),
        ].joined(separator: "\n")
        let data = Data(text.utf8)
        let t = SubagentParser.parseTranscript(head: data, body: data)
        XCTAssertEqual(t.cwd, "/work/app")
        XCTAssertEqual(t.outputTokens, 42)
        XCTAssertEqual(t.contextTokens, 145) // latest turn: 40 + 100 + 5
        XCTAssertEqual(t.model, "claude-haiku-5-5")
        XCTAssertEqual(t.currentTool, "Bash swift build")
        XCTAssertLessThan(try XCTUnwrap(t.startedAt), try XCTUnwrap(t.lastActivity))

        let done = Data((text + "\n" + user("2026-10-18T15:20:04.000Z", results: ["t2"])).utf8)
        XCTAssertNil(SubagentParser.parseTranscript(head: done, body: done).currentTool)
    }

    func testToolDescriptions() {
        XCTAssertEqual(SubagentParser.describe(tool: "Read", input: ["file_path": "/x/y/Z.swift"]), "Read Z.swift")
        XCTAssertEqual(SubagentParser.describe(tool: "Grep", input: ["pattern": "foo"]), "Grep foo")
        XCTAssertEqual(SubagentParser.describe(tool: "Bash", input: ["command": String(repeating: "x", count: 80)]).count, 5 + 48 + 1)
        XCTAssertEqual(SubagentParser.describe(tool: "Agent", input: nil), "Agent")
    }

    func testTolerantOfGarbageLines() {
        let data = Data(("{broken\n" + user("2026-10-18T15:20:00.000Z", cwd: "/w") + "\n[]\n").utf8)
        let t = SubagentParser.parseTranscript(head: data, body: data)
        XCTAssertEqual(t.cwd, "/w")
        XCTAssertEqual(t.outputTokens, 0)
    }

    // MARK: Running or done

    func testRunningRules() {
        let now = Date()
        XCTAssertTrue(run(finished: false, idle: 5).isRunning(at: now))
        XCTAssertTrue(run(finished: false, idle: 300).isRunning(at: now)) // a long command, still not stale
        XCTAssertFalse(run(finished: false, idle: 3600).isRunning(at: now)) // abandoned
        XCTAssertFalse(run(finished: true, idle: 60).isRunning(at: now))
        // Marked finished but writing again: it resumed after background work.
        XCTAssertTrue(run(finished: true, idle: 3).isRunning(at: now))
        XCTAssertTrue(run(finished: true, idle: 120, tool: "Bash sleep").isRunning(at: now))
    }

    // MARK: Watcher

    func testWatcherReadsAndRefreshesAgents() throws {
        let root = try makeDirectory()
        let sub = root.appendingPathComponent("projects/-w-app/sess-1/subagents")
        let now = Date()
        func stamp(_ offset: TimeInterval) -> String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: now.addingTimeInterval(offset))
        }
        try write(sub, id: "one", meta: ["agentType": "Explore", "description": "Look", "requestShape": "background"], lines: [
            user(stamp(-5), cwd: "/w/app"),
            assistant(stamp(-4), id: "m1", out: 7, tools: [("t1", "Read", ["file_path": "/w/app/A.swift"])]),
        ])
        let watcher = SubagentWatcher(roots: [root], horizon: 3600, discoveryInterval: 0)
        var runs = watcher.poll(now: now)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].id, "one")
        XCTAssertEqual(runs[0].sessionId, "sess-1")
        XCTAssertEqual(runs[0].cwd, "/w/app")
        XCTAssertEqual(runs[0].currentTool, "Read A.swift")
        XCTAssertTrue(runs[0].isBackground)
        XCTAssertTrue(runs[0].isRunning(at: now))

        // The agent finishes: new transcript lines and `finished: true`.
        try write(sub, id: "one", meta: ["agentType": "Explore", "description": "Look", "finished": true], lines: [
            user(stamp(-5), cwd: "/w/app"),
            assistant(stamp(-4), id: "m1", out: 7, tools: [("t1", "Read", ["file_path": "/w/app/A.swift"])]),
            user(stamp(-3), results: ["t1"]),
            assistant(stamp(-2), id: "m2", out: 9),
        ])
        runs = watcher.poll(now: now.addingTimeInterval(60))
        XCTAssertEqual(runs.count, 1)
        XCTAssertNil(runs[0].currentTool)
        XCTAssertEqual(runs[0].outputTokens, 16)
        XCTAssertFalse(runs[0].isRunning(at: now.addingTimeInterval(60)))

        // A second agent in another session shows up on the next sweep and running ones sort first.
        let other = root.appendingPathComponent("projects/-w-app/sess-2/subagents")
        try write(other, id: "two", meta: ["agentType": "Plan"], lines: [user(stamp(0), cwd: "/w/app")])
        runs = watcher.poll(now: now.addingTimeInterval(61))
        XCTAssertEqual(runs.map(\.id), ["two", "one"])
    }

    func testWatcherIgnoresMissingAndUnreadableFiles() throws {
        let root = try makeDirectory()
        let sub = root.appendingPathComponent("projects/p/s/subagents")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sub.appendingPathComponent("agent-orphan.meta.json")) // no transcript
        try write(sub, id: "bad", meta: [:], lines: ["not json"])
        XCTAssertNoThrow(SubagentWatcher(roots: [root], discoveryInterval: 0).poll())
        XCTAssertTrue(SubagentWatcher(roots: [root.appendingPathComponent("none")], discoveryInterval: 0).poll().isEmpty)
    }

    func testDefaultRootsFindClaudeDirectories() throws {
        let home = try makeDirectory()
        for name in [".claude", ".claude-work", ".claudeX", ".config"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let roots = SubagentWatcher.defaultRoots(environment: ["CLAUDE_CONFIG_DIR": home.appendingPathComponent(".claude-work").path], home: home)
        XCTAssertEqual(roots.map(\.lastPathComponent), [".claude-work", ".claude"])
    }

    /// Reads the real Claude config directories. Skipped unless PANELY_REAL_SUBAGENTS is set.
    func testRealClaudeDirectories() throws {
        guard ProcessInfo.processInfo.environment["PANELY_REAL_SUBAGENTS"] != nil else { throw XCTSkip("set PANELY_REAL_SUBAGENTS=1") }
        let runs = SubagentWatcher(horizon: 365 * 24 * 3600, discoveryInterval: 0).poll()
        for r in runs {
            print("REAL \(r.type) | \(r.summary.prefix(40)) | \(r.model ?? "?") | finished=\(r.markedFinished) | out=\(r.outputTokens) ctx=\(r.contextTokens) | cwd=\(r.cwd ?? "?") | tool=\(r.currentTool ?? "-")")
        }
        XCTAssertFalse(runs.isEmpty)
    }

    func testMatchingPicksDeepestProjectAndKeepsHomeExact() {
        let home = SubagentMatcher.Candidate(id: "home", path: "/Users/me", exactOnly: true)
        let app = SubagentMatcher.Candidate(id: "app", path: "/Users/me/app")
        let nested = SubagentMatcher.Candidate(id: "nested", path: "/Users/me/app/tools/")
        let all = [home, app, nested]
        XCTAssertEqual(SubagentMatcher.project(for: "/Users/me/app/Sources", among: all), "app")
        XCTAssertEqual(SubagentMatcher.project(for: "/Users/me/app/tools/x", among: all), "nested")
        XCTAssertEqual(SubagentMatcher.project(for: "/Users/me", among: all), "home")
        XCTAssertNil(SubagentMatcher.project(for: "/Users/me/other", among: all)) // home never swallows subfolders
        XCTAssertNil(SubagentMatcher.project(for: "/Users/me/application", among: all)) // not a path prefix match
        XCTAssertNil(SubagentMatcher.project(for: nil, among: all))
    }

    func testSameFolderIgnoresPrivateAliasAndTrailingSlash() {
        XCTAssertTrue(SubagentMatcher.sameFolder("/private/tmp/x/", "/tmp/x"))
        XCTAssertTrue(SubagentMatcher.sameFolder("/Users/me/a", "/Users/me/a/"))
        XCTAssertFalse(SubagentMatcher.sameFolder("/Users/me/a", "/Users/me/ab"))
        XCTAssertFalse(SubagentMatcher.sameFolder(nil, "/x"))
    }

    // MARK: Incremental reading

    private func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testAccumulatorFedInPiecesMatchesReadingAtOnce() {
        let all = [
            user("2026-10-18T15:20:00.000Z", cwd: "/w"),
            assistant("2026-10-18T15:20:01.000Z", id: "m1", out: 30, tools: [("t1", "Read", ["file_path": "/a/B.swift"])]),
            assistant("2026-10-18T15:20:01.500Z", id: "m1", out: 30), // the same message again
            user("2026-10-18T15:20:02.000Z", results: ["t1"]),
            assistant("2026-10-18T15:20:03.000Z", id: "m2", out: 12, input: 40, tools: [("t2", "Bash", ["command": "swift build"])]),
        ]
        let text = Data((all.joined(separator: "\n") + "\n").utf8)
        let whole = SubagentParser.parseTranscript(head: text, body: text)

        var accumulator = SubagentParser.Accumulator()
        accumulator.feedHead(text)
        accumulator.feed(Data((all[0...1].joined(separator: "\n") + "\n").utf8))
        accumulator.feed(Data((all[2...].joined(separator: "\n") + "\n").utf8))
        XCTAssertEqual(accumulator.outputTokens, whole.outputTokens)
        XCTAssertEqual(accumulator.outputTokens, 42)
        XCTAssertEqual(accumulator.contextTokens, whole.contextTokens)
        XCTAssertEqual(accumulator.currentTool, whole.currentTool)
        XCTAssertEqual(accumulator.currentTool, "Bash swift build")
        XCTAssertEqual(accumulator.lastActivity, whole.lastActivity)
        XCTAssertEqual(accumulator.cwd, "/w")
    }

    func testWatcherReadsGrowingTranscriptAndWaitsForUnfinishedLine() throws {
        let root = try makeDirectory()
        let sub = root.appendingPathComponent("projects/p/s/subagents")
        let log = sub.appendingPathComponent("agent-a.jsonl")
        let now = Date()
        try write(sub, id: "a", meta: ["agentType": "Explore"], lines: [
            user(iso(now.addingTimeInterval(-10)), cwd: "/w"),
            assistant(iso(now.addingTimeInterval(-9)), id: "m1", out: 5),
        ])
        let watcher = SubagentWatcher(roots: [root], horizon: 3600, discoveryInterval: 0)
        XCTAssertEqual(watcher.poll(now: now).first?.outputTokens, 5)

        // The agent is in the middle of writing a line: nothing of it may be counted yet.
        let next = assistant(iso(now.addingTimeInterval(-8)), id: "m2", out: 7, tools: [("t1", "Read", ["file_path": "/w/A.swift"])])
        let cut = next.index(next.startIndex, offsetBy: next.count / 2)
        try append(String(next[..<cut]), to: log)
        var run = try XCTUnwrap(watcher.poll(now: now).first)
        XCTAssertEqual(run.outputTokens, 5)
        XCTAssertNil(run.currentTool)

        try append(String(next[cut...]) + "\n", to: log)
        run = try XCTUnwrap(watcher.poll(now: now).first)
        XCTAssertEqual(run.outputTokens, 12)
        XCTAssertEqual(run.currentTool, "Read A.swift")
        XCTAssertEqual(run.cwd, "/w")

        try append(user(iso(now.addingTimeInterval(-7)), results: ["t1"]) + "\n", to: log)
        run = try XCTUnwrap(watcher.poll(now: now).first)
        XCTAssertNil(run.currentTool)
        XCTAssertEqual(run.outputTokens, 12)
    }

    func testWatcherStartsOverWhenTheTranscriptIsReplacedByAShorterFile() throws {
        let root = try makeDirectory()
        let sub = root.appendingPathComponent("projects/p/s/subagents")
        let now = Date()
        let long = [user(iso(now), cwd: "/w")] + (1...4).map { assistant(iso(now), id: "m\($0)", out: 10) }
        try write(sub, id: "a", meta: ["agentType": "Explore"], lines: long)
        let watcher = SubagentWatcher(roots: [root], horizon: 3600, discoveryInterval: 0)
        XCTAssertEqual(watcher.poll(now: now).first?.outputTokens, 40)

        try write(sub, id: "a", meta: ["agentType": "Explore"], lines: [user(iso(now), cwd: "/other"), assistant(iso(now), id: "x", out: 3)])
        let run = try XCTUnwrap(watcher.poll(now: now).first)
        XCTAssertEqual(run.outputTokens, 3)
        XCTAssertEqual(run.cwd, "/other")
    }

    func testLargeTranscriptIsReadFromItsEndButKeepsFolderAndStartFromTheHead() throws {
        let root = try makeDirectory()
        let sub = root.appendingPathComponent("projects/p/s/subagents")
        let now = Date()
        let started = now.addingTimeInterval(-100)
        let lines = [user(iso(started), cwd: "/w")] + (1...60).map { assistant(iso(now), id: "m\($0)", out: 1) }
        try write(sub, id: "a", meta: ["agentType": "Explore"], lines: lines)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: sub.appendingPathComponent("agent-a.jsonl").path)[.size] as? Int)

        let watcher = SubagentWatcher(roots: [root], horizon: 3600, discoveryInterval: 0, tailLimit: size / 4)
        let run = try XCTUnwrap(watcher.poll(now: now).first)
        XCTAssertEqual(run.cwd, "/w")
        XCTAssertEqual(run.startedAt.timeIntervalSince1970, started.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertGreaterThan(run.outputTokens, 0)
        XCTAssertLessThan(run.outputTokens, 60, "only the last part of the file is totalled")
    }
}
