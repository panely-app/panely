import Foundation

public struct GitError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct GitOutput: Sendable {
    public var data: Data
    public var truncated: Bool
    public var status: Int32

    public var text: String { String(decoding: data, as: UTF8.self) }
}

/// Runs the system `git` the way a background tool should: no pager, no prompts, no optional
/// index writes (so reading status never fights the user's own git), bounded time and output.
public enum GitRunner {
    public static let defaultLimit = 4 * 1024 * 1024

    /// Writing to a git that already exited must fail with an error, not kill the app with SIGPIPE.
    private static let ignoreBrokenPipes: Void = { signal(SIGPIPE, SIG_IGN) }()

    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var _data = Data()
        private var _truncated = false
        private var _timedOut = false

        func append(_ chunk: Data, limit: Int) {
            lock.lock(); defer { lock.unlock() }
            let room = max(0, limit - _data.count)
            if chunk.count > room { _truncated = true }
            if room > 0 { _data.append(chunk.prefix(room)) }
        }
        func markTimedOut() { lock.lock(); _timedOut = true; lock.unlock() }
        var data: Data { lock.lock(); defer { lock.unlock() }; return _data }
        var truncated: Bool { lock.lock(); defer { lock.unlock() }; return _truncated }
        var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return _timedOut }
    }

    @discardableResult
    public static func run(
        _ args: [String], at path: String, host: String? = nil, input: Data? = nil, timeout: TimeInterval = 20,
        limit: Int = defaultLimit, accepting: Set<Int32> = [0]
    ) throws -> GitOutput {
        _ = ignoreBrokenPipes
        let process = Process()
        if let host {
            // The repository is on `host`: run git there over ssh; `path` is a folder on that machine.
            guard SSHCommand.isValidHost(host) else { throw GitError("“\(host)” is not a valid SSH host") }
            SSHCommand.prepareControlDirectory()
            process.executableURL = URL(fileURLWithPath: SSHCommand.executable)
            process.arguments = SSHCommand.backgroundArguments(host: host, remoteCommand: SSHCommand.gitCommand(args: args, at: path))
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["--no-pager", "--literal-pathspecs"] + args
            process.currentDirectoryURL = URL(fileURLWithPath: path)
        }
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let stdout = Capture(), stderr = Capture()
        let group = DispatchGroup()
        for (pipe, capture, cap) in [(out, stdout, limit), (err, stderr, 64 * 1024)] {
            group.enter()
            DispatchQueue.global().async {
                // Keep draining past the limit so the child never blocks on a full pipe.
                while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
                    capture.append(chunk, limit: cap)
                }
                group.leave()
            }
        }

        do { try process.run() } catch {
            try? out.fileHandleForWriting.close(); try? err.fileHandleForWriting.close()
            try? stdin?.fileHandleForWriting.close()
            group.wait()
            throw GitError("Could not start git: \(error.localizedDescription)")
        }
        if let stdin, let input {
            // On its own thread so a large input cannot stall us while git is busy writing output.
            DispatchQueue.global().async {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }
        let killer = DispatchWorkItem {
            if process.isRunning { stdout.markTimedOut(); process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        group.wait()

        if stdout.timedOut { throw GitError("git timed out after \(Int(timeout)) seconds") }
        let status = process.terminationStatus
        guard accepting.contains(status) else {
            let message = String(decoding: stderr.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message.isEmpty ? "git exited with status \(status)" : message)
        }
        return GitOutput(data: stdout.data, truncated: stdout.truncated, status: status)
    }
}
