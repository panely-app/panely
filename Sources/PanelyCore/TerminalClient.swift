import Darwin
import Foundation

/// One attached terminal: a connection to the server for a single session.
public final class TerminalSessionClient: @unchecked Sendable {
    public enum Event: Sendable {
        case opened(pid: Int32, created: Bool)
        /// The history has been replayed; later output is new.
        case live
        case output(Data)
        case exited(Int32)
        case failed(String)
        case disconnected
    }

    private let fd: Int32
    private let queue = DispatchQueue(label: "panely.terminal-client")
    private let handlerQueue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var parser = TerminalFrameParser()
    private var closed = false
    private var handler: (@Sendable (Event) -> Void)?

    /// nil when the server cannot be reached. Events arrive on `handlerQueue`.
    public init?(socketPath: String, handlerQueue: DispatchQueue = .main) {
        let fd = TerminalSocket.connect(path: socketPath)
        guard fd >= 0 else { return nil }
        self.fd = fd
        self.handlerQueue = handlerQueue
    }

    deinit { shutDown(notify: false) }

    public func open(_ request: OpenRequest, handler: @escaping @Sendable (Event) -> Void) {
        queue.async { [self] in
            guard !closed, self.handler == nil else { return }
            self.handler = handler
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readable() }
            source.resume()
            readSource = source
            write(TerminalFrame.encode(.open, json: request))
        }
    }

    public func sendInput(_ bytes: some Collection<UInt8>) {
        let data = Data(bytes)
        queue.async { [self] in write(TerminalFrame.encode(.input, data)) }
    }

    public func resize(cols: Int, rows: Int) {
        queue.async { [self] in write(TerminalFrame.encode(.resize, TerminalFrame.resizePayload(cols: cols, rows: rows))) }
    }

    /// Ends the session this connection is attached to.
    public func endSession() {
        queue.async { [self] in write(TerminalFrame.encode(.kill)) }
    }

    /// Drops the connection; the session keeps running on the server.
    public func close() {
        queue.async { [self] in shutDown(notify: false) }
    }

    private func readable() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(fd, &buffer, buffer.count)
        guard count > 0 else {
            if count == 0 || (errno != EAGAIN && errno != EINTR) { shutDown(notify: true) }
            return
        }
        for frame in parser.append(Data(buffer[0..<count])) {
            switch frame.type {
            case .opened:
                if let reply = try? JSONDecoder().decode(OpenedReply.self, from: frame.payload) {
                    deliver(.opened(pid: reply.pid, created: reply.created))
                }
            case .live:
                deliver(.live)
            case .output:
                deliver(.output(frame.payload))
            case .exited:
                let code = frame.payload.count == 4 ? Int32(bitPattern: frame.payload.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }) : 0
                deliver(.exited(code))
            case .failure:
                deliver(.failed(String(decoding: frame.payload, as: UTF8.self)))
            default:
                break
            }
        }
        if parser.isCorrupt { shutDown(notify: true) }
    }

    private func deliver(_ event: Event) {
        guard let handler else { return }
        handlerQueue.async { handler(event) }
    }

    private func shutDown(notify: Bool) {
        guard !closed else { return }
        closed = true
        readSource?.cancel()
        readSource = nil
        Darwin.close(fd)
        if notify { deliver(.disconnected) }
        handler = nil
    }

    private func write(_ data: Data) {
        guard !closed else { return }
        var offset = 0
        data.withUnsafeBytes { raw in
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n > 0 { offset += n; continue }
                if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                shutDown(notify: true)
                return
            }
        }
    }
}

/// One-shot requests to the server that do not attach to a session.
public enum TerminalControl {
    private static func request(socketPath: String, _ frame: Data, expectReply: Bool) -> Data? {
        let fd = TerminalSocket.connect(path: socketPath)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let sent = frame.withUnsafeBytes { write(fd, $0.baseAddress, frame.count) }
        guard sent == frame.count else { return nil }
        guard expectReply else { return Data() }
        var parser = TerminalFrameParser()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { return nil }
            for reply in parser.append(Data(buffer[0..<count])) where reply.type == .sessions || reply.type == .access || reply.type == .build {
                return reply.payload
            }
        }
    }

    /// nil when the server is not running.
    public static func sessions(socketPath: String) -> [SessionInfo]? {
        guard let data = request(socketPath: socketPath, TerminalFrame.encode(.list), expectReply: true) else { return nil }
        return try? JSONDecoder().decode([SessionInfo].self, from: data)
    }

    /// Which build the running server is; nil when it is not running or too old to say.
    public static func serverBuild(socketPath: String) -> ServerBuild? {
        guard let data = request(socketPath: socketPath, TerminalFrame.encode(.version), expectReply: true) else { return nil }
        return try? JSONDecoder().decode(ServerBuild.self, from: data)
    }

    /// What the running server may read; nil when it is not running.
    public static func accessReport(socketPath: String) -> AccessReport? {
        guard let data = request(socketPath: socketPath, TerminalFrame.encode(.probeAccess), expectReply: true) else { return nil }
        return try? JSONDecoder().decode(AccessReport.self, from: data)
    }

    public static func end(sessionIDs: [String], socketPath: String) {
        let fd = TerminalSocket.connect(path: socketPath)
        guard fd >= 0 else { return }
        defer { close(fd) }
        for id in sessionIDs {
            let frame = TerminalFrame.encode(.killSession, json: SessionRef(id: id))
            _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, frame.count) }
        }
    }

    /// Ends every session and stops the server.
    public static func shutdown(socketPath: String) {
        _ = request(socketPath: socketPath, TerminalFrame.encode(.shutdown), expectReply: false)
    }
}

public enum TerminalServerLauncher {
    /// Starts the server executable unless one already answers on `socketPath`.
    @discardableResult
    public static func ensureRunning(socketPath: String, executable: URL, idleExit: Int = 30) -> Bool {
        if TerminalControl.sessions(socketPath: socketPath) != nil { return true }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--socket", socketPath, "--idle-exit", String(idleExit)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        for _ in 0..<60 {
            if TerminalControl.sessions(socketPath: socketPath) != nil { return true }
            usleep(50_000)
        }
        return false
    }

    /// Environment for new shells: the app's own plus what terminal programs expect.
    public static func shellEnvironment(base: [String: String]) -> [String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Panely"
        if env["LANG"] == nil && env["LC_ALL"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env.map { "\($0.key)=\($0.value)" }.sorted()
    }
}
