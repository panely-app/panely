import Foundation

public enum AgentKind: String, Sendable, Equatable {
    case claude, codex

    public var displayName: String { self == .claude ? "Claude" : "Codex" }

    /// Which agent a process is, from its executable path and, for `node`, its arguments.
    public static func detect(executablePath: String, arguments: [String] = []) -> AgentKind? {
        let path = executablePath.lowercased()
        let name = (path as NSString).lastPathComponent
        if name == "claude" || path.contains("/claude/versions/") { return .claude }
        if name == "codex" || path.contains("/@openai/codex") { return .codex }
        if name == "node" {
            let script = arguments.dropFirst().first?.lowercased() ?? ""
            if script.contains("claude-code") || (script as NSString).lastPathComponent == "claude" { return .claude }
            if script.contains("@openai/codex") || (script as NSString).lastPathComponent == "codex.js" { return .codex }
        }
        return nil
    }
}

public struct UsageWindow: Equatable, Sendable {
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(label: String, usedPercent: Double, resetsAt: Date?) {
        self.label = label; self.usedPercent = usedPercent; self.resetsAt = resetsAt
    }

    /// A window whose reset time has passed starts over, whatever the last reading said.
    public func used(at now: Date) -> Double {
        if let resetsAt, resetsAt <= now { return 0 }
        return min(100, max(0, usedPercent))
    }

    public func remaining(at now: Date) -> Double { 100 - used(at: now) }

    /// "3h 12m", "2d 4h" or "45m"; nil when there is no reset time or it has passed.
    public func resetText(at now: Date) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let minutes = Int(resetsAt.timeIntervalSince(now) / 60)
        if minutes >= 24 * 60 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(max(minutes, 1))m"
    }
}

public struct AgentUsage: Equatable, Sendable {
    public var agent: AgentKind
    public var plan: String?
    public var windows: [UsageWindow]

    public init(agent: AgentKind, plan: String?, windows: [UsageWindow]) {
        self.agent = agent; self.plan = plan; self.windows = windows
    }
}

public enum AgentUsageParser {
    private static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 300: return "5h"
        case 10080: return "Week"
        case let m where m % 1440 == 0: return "\(m / 1440)d"
        case let m where m % 60 == 0: return "\(m / 60)h"
        default: return "\(minutes)m"
        }
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    /// One `token_count` line from a Codex rollout file.
    public static func codex(line: String) -> AgentUsage? {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["payload"] as? [String: Any],
              let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        var windows: [UsageWindow] = []
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let used = number(w["used_percent"]) else { continue }
            let minutes = Int(number(w["window_minutes"]) ?? 0)
            let reset = number(w["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            windows.append(UsageWindow(label: minutes > 0 ? windowLabel(minutes: minutes) : key, usedPercent: used, resetsAt: reset))
        }
        guard !windows.isEmpty else { return nil }
        return AgentUsage(agent: .codex, plan: limits["plan_type"] as? String, windows: windows)
    }

    /// The `get_usage` response of Claude Code (the object under `response.response`).
    public static func claude(_ object: [String: Any]) -> AgentUsage? {
        guard (object["rate_limits_available"] as? Bool) != false,
              let limits = object["rate_limits"] as? [String: Any] else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var windows: [UsageWindow] = []
        for (key, label) in [("five_hour", "5h"), ("seven_day", "Week")] {
            guard let w = limits[key] as? [String: Any], let used = number(w["utilization"]) else { continue }
            let reset = (w["resets_at"] as? String).flatMap { formatter.date(from: $0) ?? plain.date(from: $0) }
            windows.append(UsageWindow(label: label, usedPercent: used, resetsAt: reset))
        }
        guard !windows.isEmpty else { return nil }
        return AgentUsage(agent: .claude, plan: object["subscription_type"] as? String, windows: windows)
    }
}

/// Codex writes its rate-limit readings into every session file; the newest reading wins.
public enum CodexUsageReader {
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
    }

    public static func latest(sessionsDirectory: URL = defaultDirectory) -> AgentUsage? {
        guard let walker = FileManager.default.enumerator(
            at: sessionsDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        var files: [(url: URL, date: Date)] = []
        for case let url as URL in walker where url.lastPathComponent.hasPrefix("rollout-") && url.pathExtension == "jsonl" {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            files.append((url, date))
        }
        for file in files.sorted(by: { $0.date > $1.date }).prefix(6) {
            if let usage = lastUsage(in: file.url) { return usage }
        }
        return nil
    }

    private static func lastUsage(in url: URL) -> AgentUsage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 768 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            if let usage = AgentUsageParser.codex(line: String(line)) { return usage }
        }
        return nil
    }
}

/// Asks the `claude` program itself for the subscription limits (its `get_usage` control request),
/// so no credentials are read here. The program is started without hooks and MCP servers and ends
/// right after answering.
public enum ClaudeUsageClient {
    public static func fetch(executable: URL, timeout: TimeInterval = 15) -> AgentUsage? {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config", "--disable-slash-commands",
                             "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let lock = NSLock()
        var buffer = Data()
        var result: AgentUsage?
        let done = DispatchSemaphore(value: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock(); defer { lock.unlock() }
            guard !chunk.isEmpty else { done.signal(); return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      object["type"] as? String == "control_response",
                      let response = object["response"] as? [String: Any],
                      response["request_id"] as? String == "usage" else { continue }
                result = (response["response"] as? [String: Any]).flatMap(AgentUsageParser.claude)
                done.signal()
            }
        }
        do { try process.run() } catch { return nil }
        func send(_ id: String, _ subtype: String) {
            let message: [String: Any] = ["type": "control_request", "request_id": id, "request": ["subtype": subtype]]
            if let data = try? JSONSerialization.data(withJSONObject: message) {
                input.fileHandleForWriting.write(data + Data([0x0A]))
            }
        }
        send("init", "initialize")
        send("usage", "get_usage")
        _ = done.wait(timeout: .now() + timeout)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        process.terminate()
        lock.lock(); defer { lock.unlock() }
        return result
    }
}
