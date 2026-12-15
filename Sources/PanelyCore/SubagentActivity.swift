import Foundation

/// One subagent that Claude Code started, read from the files it keeps under
/// `<config>/projects/<project>/<session>/subagents/` (`agent-<id>.meta.json` and `agent-<id>.jsonl`).
/// This is Claude Code's own on-disk format, not a documented interface, so everything here is tolerant:
/// unknown or missing fields are skipped and a file that cannot be read is ignored.
public struct SubagentRun: Identifiable, Equatable, Sendable {
    public var id: String
    public var sessionId: String
    public var type: String
    public var summary: String
    public var model: String?
    public var isBackground: Bool
    /// Folder the parent session was in when it started this agent.
    public var cwd: String?
    public var startedAt: Date
    public var lastActivity: Date
    /// `finished` in the meta file. It is not final: an agent that waits for background work is marked
    /// finished at its first stop and keeps writing when that work completes.
    public var markedFinished: Bool
    public var outputTokens: Int
    /// Size of the agent's context at its latest turn.
    public var contextTokens: Int
    /// The tool the agent has called and not yet had an answer for, such as `Read GitRunner.swift`.
    public var currentTool: String?

    /// Without a file change for this long, an agent that is marked finished and waits on nothing is done.
    public static let quietWindow: TimeInterval = 20
    /// An unfinished agent, or one waiting on a tool, may be silent for a long command; past this it is stale.
    public static let staleWindow: TimeInterval = 15 * 60

    public func isRunning(at now: Date) -> Bool {
        let idle = now.timeIntervalSince(lastActivity)
        if markedFinished && currentTool == nil { return idle < Self.quietWindow }
        return idle < Self.staleWindow
    }
}

public enum SubagentParser {
    private static let timestamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public struct Meta: Equatable, Sendable {
        public var type: String
        public var summary: String
        public var model: String?
        public var isBackground: Bool
        public var finished: Bool
    }

    public static func parseMeta(_ data: Data) -> Meta? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Meta(
            type: object["agentType"] as? String ?? "agent",
            summary: object["description"] as? String ?? "",
            model: object["model"] as? String,
            isBackground: (object["requestShape"] as? String) == "background",
            finished: object["finished"] as? Bool ?? false
        )
    }

    public struct Transcript: Equatable, Sendable {
        public var cwd: String?
        public var startedAt: Date?
        public var lastActivity: Date?
        public var model: String?
        public var outputTokens = 0
        public var contextTokens = 0
        public var currentTool: String?
    }

    /// Totals a transcript line by line, so a file that keeps growing is read again from where it stopped.
    public struct Accumulator: Sendable {
        public private(set) var cwd: String?
        public private(set) var startedAt: Date?
        public private(set) var lastActivity: Date?
        public private(set) var model: String?
        public private(set) var contextTokens = 0
        private var finishedOutput = 0
        private var currentMessage: String?
        private var currentOutput = 0
        private var pending: [(id: String, label: String)] = []

        public init() {}

        public var outputTokens: Int { finishedOutput + currentOutput }
        public var currentTool: String? { pending.last?.label }

        /// Takes the folder and start time from the first readable line at the beginning of the file.
        public mutating func feedHead(_ data: Data) {
            guard let entry = SubagentParser.lines(data).lazy.compactMap(SubagentParser.object).first else { return }
            cwd = entry["cwd"] as? String
            startedAt = (entry["timestamp"] as? String).flatMap(SubagentParser.timestamps.date(from:))
        }

        /// Takes whole lines; the caller keeps an unfinished last line for the next read.
        public mutating func feed(_ data: Data) {
            for line in SubagentParser.lines(data) { feed(line: line) }
        }

        private mutating func feed(line: Data) {
            guard let entry = SubagentParser.object(line) else { return }
            if let date = (entry["timestamp"] as? String).flatMap(SubagentParser.timestamps.date(from:)) { lastActivity = date }
            guard let message = entry["message"] as? [String: Any] else { return }
            if let usage = message["usage"] as? [String: Any], let out = usage["output_tokens"] as? Int {
                // A message split over several lines repeats its usage on each; count it once.
                let id = message["id"] as? String
                if let id, id == currentMessage {
                    currentOutput = out
                } else {
                    finishedOutput += currentOutput
                    currentMessage = id
                    currentOutput = out
                }
                let input = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0)
                    + (usage["cache_creation_input_tokens"] as? Int ?? 0)
                if input > 0 { contextTokens = input }
            }
            if let model = message["model"] as? String { self.model = model }
            guard let content = message["content"] as? [[String: Any]] else { return }
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    if let id = block["id"] as? String {
                        pending.append((id, SubagentParser.describe(tool: block["name"] as? String ?? "tool", input: block["input"] as? [String: Any])))
                        // A call that was never answered (an aborted run) must not pile up forever.
                        if pending.count > 64 { pending.removeFirst(pending.count - 64) }
                    }
                case "tool_result":
                    if let id = block["tool_use_id"] as? String { pending.removeAll { $0.id == id } }
                default: break
                }
            }
        }
    }

    /// Reads a whole transcript at once. `head` is the start of the file (for the start time and folder), `body`
    /// the part to total up, normally the whole file or just its end when the file is large.
    public static func parseTranscript(head: Data, body: Data) -> Transcript {
        var accumulator = Accumulator()
        accumulator.feedHead(head)
        accumulator.feed(body)
        return Transcript(
            cwd: accumulator.cwd, startedAt: accumulator.startedAt, lastActivity: accumulator.lastActivity,
            model: accumulator.model, outputTokens: accumulator.outputTokens,
            contextTokens: accumulator.contextTokens, currentTool: accumulator.currentTool
        )
    }

    private static func lines(_ data: Data) -> [Data] {
        data.split(separator: 10, omittingEmptySubsequences: true).map { Data($0) }
    }

    private static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// `Read GitRunner.swift`, `Bash swift build`, `Grep pattern`: the tool and its most telling argument.
    static func describe(tool: String, input: [String: Any]?) -> String {
        guard let input else { return tool }
        func short(_ s: String, _ n: Int = 48) -> String {
            let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return one.count > n ? String(one.prefix(n)) + "…" : one
        }
        for key in ["file_path", "path", "notebook_path"] {
            if let value = input[key] as? String, !value.isEmpty { return "\(tool) \((value as NSString).lastPathComponent)" }
        }
        for key in ["command", "pattern", "query", "url", "description", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty { return "\(tool) \(short(value))" }
        }
        return tool
    }
}

/// Finds subagent folders under the Claude config directories and keeps their state up to date.
/// Not thread safe: call `poll` from one queue. Unchanged files are served from a cache, and the full
/// directory sweep only runs every `discoveryInterval` seconds.
public final class SubagentWatcher: @unchecked Sendable {
    public static func defaultRoots(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var roots: [URL] = []
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty { roots.append(URL(fileURLWithPath: dir)) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        for name in names.sorted() where name == ".claude" || name.hasPrefix(".claude-") {
            roots.append(home.appendingPathComponent(name))
        }
        var seen = Set<String>()
        return roots.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private struct Stamp: Equatable { var jsonl: Date; var size: Int; var meta: Date }

    private let roots: [URL]
    private let horizon: TimeInterval
    private let discoveryInterval: TimeInterval
    private var directories: [URL] = []
    private var lastDiscovery = Date.distantPast
    /// What is known about one agent: the files' state, its run, and how far its transcript has been read.
    private struct Entry {
        var stamp: Stamp
        var run: SubagentRun?
        var accumulator = SubagentParser.Accumulator()
        /// Bytes of the transcript already read, always ending on a line boundary.
        var offset: UInt64 = 0
    }

    private var entries: [String: Entry] = [:]
    /// A transcript larger than this is only read from its last `tailLimit` bytes.
    private let tailLimit: Int

    public init(
        roots: [URL] = SubagentWatcher.defaultRoots(), horizon: TimeInterval = 6 * 3600,
        discoveryInterval: TimeInterval = 15, tailLimit: Int = 2 * 1024 * 1024
    ) {
        self.roots = roots
        self.horizon = horizon
        self.discoveryInterval = discoveryInterval
        self.tailLimit = tailLimit
    }

    /// Running agents first, then the most recently active.
    public func poll(now: Date = Date()) -> [SubagentRun] {
        if now.timeIntervalSince(lastDiscovery) >= discoveryInterval {
            directories = discover(now: now)
            lastDiscovery = now
        }
        var runs: [SubagentRun] = []
        var live = Set<String>()
        for directory in directories {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where name.hasPrefix("agent-") && name.hasSuffix(".meta.json") {
                let id = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
                let key = directory.appendingPathComponent(id).path
                live.insert(key)
                if let run = load(directory: directory, id: id, key: key), now.timeIntervalSince(run.lastActivity) < horizon {
                    runs.append(run)
                }
            }
        }
        entries = entries.filter { live.contains($0.key) }
        return runs.sorted {
            let a = $0.isRunning(at: now), b = $1.isRunning(at: now)
            return a != b ? a : $0.lastActivity > $1.lastActivity
        }
    }

    private func discover(now: Date) -> [URL] {
        let manager = FileManager.default
        var found: [URL] = []
        for root in roots {
            let projects = root.appendingPathComponent("projects")
            for project in (try? manager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
                for session in (try? manager.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? [] {
                    let sub = session.appendingPathComponent("subagents", isDirectory: true)
                    guard let values = try? sub.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                          values.isDirectory == true, let changed = values.contentModificationDate,
                          now.timeIntervalSince(changed) < horizon else { continue }
                    found.append(sub)
                }
            }
        }
        return found
    }

    private func modified(_ url: URL) -> (Date, Int)? {
        guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = v.contentModificationDate else { return nil }
        return (date, v.fileSize ?? 0)
    }

    private func load(directory: URL, id: String, key: String) -> SubagentRun? {
        let metaURL = directory.appendingPathComponent("agent-\(id).meta.json")
        let logURL = directory.appendingPathComponent("agent-\(id).jsonl")
        guard let (metaDate, _) = modified(metaURL), let (logDate, size) = modified(logURL) else { return nil }
        let stamp = Stamp(jsonl: logDate, size: size, meta: metaDate)
        var entry = entries[key] ?? Entry(stamp: Stamp(jsonl: .distantPast, size: -1, meta: .distantPast))
        if entry.stamp == stamp { return entry.run }
        guard let metaData = try? Data(contentsOf: metaURL), let meta = SubagentParser.parseMeta(metaData) else {
            entry.stamp = stamp
            entry.run = nil
            entries[key] = entry
            return nil
        }
        if entry.stamp.jsonl != stamp.jsonl || entry.stamp.size != stamp.size { advance(&entry, logURL: logURL, size: size) }
        entry.stamp = stamp
        let t = entry.accumulator
        let session = logURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        entry.run = SubagentRun(
            id: id, sessionId: session, type: meta.type, summary: meta.summary, model: t.model ?? meta.model,
            isBackground: meta.isBackground, cwd: t.cwd, startedAt: t.startedAt ?? logDate,
            lastActivity: max(t.lastActivity ?? logDate, logDate), markedFinished: meta.finished,
            outputTokens: t.outputTokens, contextTokens: t.contextTokens, currentTool: t.currentTool
        )
        entries[key] = entry
        return entry.run
    }

    /// Reads what was appended since last time. Only whole lines are taken, so a line still being written is
    /// picked up complete on the next poll. A first read of a very large file starts `tailLimit` bytes from the end.
    private func advance(_ entry: inout Entry, logURL: URL, size: Int) {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return }
        defer { try? handle.close() }
        var cutLine = false
        if entry.offset == 0 || size < Int(entry.offset) { // first read, or the file was replaced by a shorter one
            entry.accumulator = SubagentParser.Accumulator()
            entry.offset = 0
            entry.accumulator.feedHead((try? handle.read(upToCount: 16 * 1024)) ?? Data())
            if size > tailLimit {
                entry.offset = UInt64(size - tailLimit)
                cutLine = true
            }
        }
        try? handle.seek(toOffset: entry.offset)
        guard var data = try? handle.readToEnd(), !data.isEmpty else { return }
        var consumed = 0
        if cutLine {
            // The tail starts in the middle of a line; drop that line.
            guard let newline = data.firstIndex(of: 10) else { return }
            consumed = newline - data.startIndex + 1
            data = Data(data.suffix(from: newline + 1))
        }
        guard let last = data.lastIndex(of: 10) else { entry.offset += UInt64(consumed); return }
        let complete = data.prefix(through: last)
        entry.accumulator.feed(complete)
        entry.offset += UInt64(consumed + complete.count)
    }
}

/// Decides which project an agent belongs to from the folder its session was in.
public enum SubagentMatcher {
    public struct Candidate<ID> {
        public var id: ID
        public var path: String
        /// Only an agent started in exactly this folder matches; used for Home, which contains everything.
        public var exactOnly: Bool
        public init(id: ID, path: String, exactOnly: Bool = false) {
            self.id = id; self.path = path; self.exactOnly = exactOnly
        }
    }

    /// The deepest project that contains `cwd`.
    public static func project<ID>(for cwd: String?, among candidates: [Candidate<ID>]) -> ID? {
        guard let cwd else { return nil }
        let folder = normalize(cwd)
        var best: (ID, Int)?
        for candidate in candidates {
            let root = normalize(candidate.path)
            let matches = folder == root || (!candidate.exactOnly && folder.hasPrefix(root == "/" ? "/" : root + "/"))
            if matches, root.count >= (best?.1 ?? -1) { best = (candidate.id, root.count) }
        }
        return best?.0
    }

    /// True when both name the same folder, ignoring a trailing slash and the `/private` alias of /tmp, /var and /etc.
    public static func sameFolder(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return normalize(a) == normalize(b)
    }

    static func normalize(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        for alias in ["/private/tmp", "/private/var", "/private/etc"] where p == alias || p.hasPrefix(alias + "/") {
            p.removeFirst("/private".count)
        }
        return p
    }
}
