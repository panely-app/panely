import Darwin
import Foundation

/// Finds the AI agent (Claude Code or Codex) running under a shell, by walking its child processes.
public enum AgentProbe {
    public struct Found {
        public let kind: AgentKind
        public let executable: URL
    }

    public static func find(under shellPid: pid_t) -> Found? {
        var queue: [(pid: pid_t, depth: Int)] = [(shellPid, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 200 {
            let (pid, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, let path = executablePath(of: pid) {
                let args = (path as NSString).lastPathComponent == "node" ? arguments(of: pid) : []
                if let kind = AgentKind.detect(executablePath: path, arguments: args) {
                    return Found(kind: kind, executable: URL(fileURLWithPath: path))
                }
            }
            if depth < 6 { queue += children(of: pid).map { ($0, depth + 1) } }
        }
        return nil
    }

    private static let shellNames: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "csh", "nu", "login"]

    /// Shells and the wrappers that sit between a terminal and its shell (Kiro CLI's terminal proxy).
    static func isShellLike(path: String) -> Bool {
        let lower = path.lowercased()
        return shellNames.contains((lower as NSString).lastPathComponent)
            || lower.contains("kiro-cli") || lower.contains("/q-term") || lower.hasSuffix("/qterm")
    }

    /// The program a shell is currently running (the first process below it that is not itself a
    /// shell), or nil when the shell is idle at its prompt.
    public static func foregroundCommand(under shellPid: pid_t) -> String? {
        var queue: [(pid: pid_t, depth: Int)] = [(shellPid, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 200 {
            let (pid, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, let path = executablePath(of: pid), !isShellLike(path: path) {
                return (path as NSString).lastPathComponent
            }
            if depth < 6 { queue += children(of: pid).map { ($0, depth + 1) } }
        }
        return nil
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// argv of a process, read the way `ps` does (KERN_PROCARGS2).
    private static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let argc = Int(buffer[0]) | Int(buffer[1]) << 8 | Int(buffer[2]) << 16 | Int(buffer[3]) << 24
        var parts = buffer[4..<size].split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        parts.removeFirst() // the executable path comes first, then padding, then argv
        let argv = parts.drop { $0.isEmpty }
        return Array(argv.prefix(argc))
    }
}
