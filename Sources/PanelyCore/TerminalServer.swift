import Darwin
import Foundation

public enum TerminalServerError: Error, Equatable {
    case alreadyRunning
    case socket(String)
}

/// Owns the shells so they outlive the app. Clients connect over a Unix socket, attach to a
/// session by id and get the recent output replayed; closing a connection never ends a session.
public final class TerminalServer: @unchecked Sendable {
    public static let ringLimit = 1 << 20

    private let socketPath: String
    private let idleExit: TimeInterval?
    private let queue = DispatchQueue(label: "panely.terminal-server")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var sessions: [String: Session] = [:]
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var idleTimer: DispatchSourceTimer?
    private var running = false
    private let build = ServerBuild.current()
    /// Called once, on the server queue, when the server has stopped by itself.
    public var onStop: (@Sendable () -> Void)?

    /// - Parameter idleExit: stop after this long with no sessions and no clients; nil never stops.
    public init(socketPath: String, idleExit: TimeInterval? = nil) {
        self.socketPath = socketPath
        self.idleExit = idleExit
    }

    // MARK: Lifecycle

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        if TerminalSocket.connect(path: socketPath) >= 0 { throw TerminalServerError.alreadyRunning }
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TerminalServerError.socket("socket: \(String(cString: strerror(errno)))") }
        guard let address = TerminalSocket.address(path: socketPath) else {
            close(fd)
            throw TerminalServerError.socket("socket path is too long")
        }
        var addr = address
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw TerminalServerError.socket("bind/listen: \(message)")
        }
        chmod(socketPath, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClients() }
        source.resume()
        acceptSource = source
        queue.sync { running = true; updateIdleTimer() }
    }

    /// Stops listening and drops every client. Sessions are ended too when `endSessions` is true.
    public func stop(endSessions: Bool = true) {
        queue.sync { shutDown(endSessions: endSessions) }
    }

    private func shutDown(endSessions: Bool) {
        guard running else { return }
        running = false
        idleTimer?.cancel()
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(socketPath)
        for connection in connections.values { connection.close() }
        connections = [:]
        if endSessions { for session in sessions.values { session.terminate() } }
    }

    private func updateIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        guard running, let idleExit, sessions.isEmpty, connections.isEmpty else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + idleExit)
        timer.setEventHandler { [weak self] in
            guard let self, self.sessions.isEmpty, self.connections.isEmpty else { return }
            self.shutDown(endSessions: false)
            self.onStop?()
        }
        timer.resume()
        idleTimer = timer
    }

    // MARK: Connections

    private func acceptClients() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { return }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            let connection = Connection(fd: fd, queue: queue)
            connection.onFrame = { [weak self, unowned connection] type, payload in
                self?.handle(type, payload, from: connection)
            }
            connection.onClose = { [weak self, unowned connection] in self?.dropped(connection) }
            connections[ObjectIdentifier(connection)] = connection
            connection.start()
            updateIdleTimer()
        }
    }

    private func dropped(_ connection: Connection) {
        connection.session?.clients.removeAll { $0 === connection }
        connection.session = nil
        connections[ObjectIdentifier(connection)] = nil
        updateIdleTimer()
    }

    private func handle(_ type: TerminalFrameType, _ payload: Data, from connection: Connection) {
        switch type {
        case .open:
            guard connection.session == nil, let request = try? JSONDecoder().decode(OpenRequest.self, from: payload) else { return }
            open(request, for: connection)
        case .input:
            connection.session?.write(payload)
        case .resize:
            if let size = TerminalFrame.parseResize(payload) { connection.session?.resize(cols: size.cols, rows: size.rows) }
        case .kill:
            connection.session?.terminate()
        case .list:
            let infos = sessions.values.map { SessionInfo(id: $0.id, pid: $0.pid, cwd: $0.cwd) }.sorted { $0.id < $1.id }
            connection.send(TerminalFrame.encode(.sessions, json: infos))
        case .version:
            connection.send(TerminalFrame.encode(.build, json: build))
        case .probeAccess:
            connection.send(TerminalFrame.encode(.access, json: AccessReport.probe()))
        case .killSession:
            if let ref = try? JSONDecoder().decode(SessionRef.self, from: payload) { sessions[ref.id]?.terminate() }
        case .shutdown:
            for session in sessions.values { session.terminate() }
            queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.shutDown(endSessions: true)
                self.onStop?()
            }
        default:
            break
        }
    }

    private func open(_ request: OpenRequest, for connection: Connection) {
        let session: Session
        let created: Bool
        if let existing = sessions[request.id] {
            session = existing
            created = false
        } else {
            guard let spawned = Session.spawn(request, queue: queue) else {
                connection.send(TerminalFrame.encode(.failure, Data("Could not start \(request.shell)".utf8)))
                return
            }
            session = spawned
            created = true
            session.onExit = { [weak self] session, status in self?.ended(session, status: status) }
            sessions[request.id] = session
        }
        connection.session = session
        connection.send(TerminalFrame.encode(.opened, json: OpenedReply(pid: session.pid, created: created)))
        session.replay(to: connection)
        connection.send(TerminalFrame.encode(.live))
        session.clients.append(connection)
        if !created { session.resize(cols: request.cols, rows: request.rows) }
        updateIdleTimer()
    }

    private func ended(_ session: Session, status: Int32) {
        sessions[session.id] = nil
        var code = status.bigEndian
        let frame = TerminalFrame.encode(.exited, withUnsafeBytes(of: &code) { Data($0) })
        for client in session.clients {
            client.send(frame)
            client.session = nil
        }
        session.clients = []
        updateIdleTimer()
    }
}

// MARK: - Socket helpers

public enum TerminalSocket {
    static func address(path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            for (i, byte) in bytes.enumerated() { buffer[i] = UInt8(bitPattern: byte) }
        }
        return addr
    }

    /// A connected blocking socket, or -1.
    public static func connect(path: String) -> Int32 {
        guard var addr = address(path: path) else { return -1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 { close(fd); return -1 }
        return fd
    }
}

// MARK: - Connection

private final class Connection {
    let fd: Int32
    private let queue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var parser = TerminalFrameParser()
    private var pending = Data()
    private var closed = false
    var session: Session?
    var onFrame: ((TerminalFrameType, Data) -> Void)?
    var onClose: (() -> Void)?

    private static let pendingLimit = 32 << 20

    init(fd: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.queue = queue
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readable() }
        source.resume()
        readSource = source
    }

    private func readable() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            for frame in parser.append(Data(buffer[0..<count])) { onFrame?(frame.type, frame.payload) }
            if parser.isCorrupt { close() }
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            close()
        }
    }

    func send(_ data: Data) {
        guard !closed else { return }
        if pending.isEmpty {
            let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
            if written == data.count { return }
            if written < 0 && errno != EAGAIN && errno != EINTR { close(); return }
            pending = written > 0 ? data.dropFirst(written) : data
        } else {
            pending.append(data)
        }
        if pending.count > Self.pendingLimit { close(); return }
        if writeSource == nil {
            let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.flush() }
            source.resume()
            writeSource = source
        }
    }

    private func flush() {
        let written = pending.withUnsafeBytes { write(fd, $0.baseAddress, pending.count) }
        if written > 0 { pending = Data(pending.dropFirst(written)) }
        else if written < 0 && errno != EAGAIN && errno != EINTR { close(); return }
        if pending.isEmpty {
            writeSource?.cancel()
            writeSource = nil
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        readSource?.cancel()
        writeSource?.cancel()
        readSource = nil
        writeSource = nil
        Darwin.close(fd)
        onClose?()
    }
}

// MARK: - Session

private final class Session {
    let id: String
    let pid: pid_t
    let cwd: String
    private let master: Int32
    private let queue: DispatchQueue
    private let inputQueue = DispatchQueue(label: "panely.terminal-input")
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var ring = Data()
    private var ended = false
    var clients: [Connection] = []
    var onExit: ((Session, Int32) -> Void)?

    private init(id: String, pid: pid_t, master: Int32, cwd: String, queue: DispatchQueue) {
        self.id = id; self.pid = pid; self.master = master; self.cwd = cwd; self.queue = queue
    }

    static func spawn(_ request: OpenRequest, queue: DispatchQueue) -> Session? {
        guard FileManager.default.isExecutableFile(atPath: request.shell) else { return nil }
        var size = winsize(ws_row: UInt16(clamping: max(request.rows, 1)), ws_col: UInt16(clamping: max(request.cols, 1)),
                           ws_xpixel: 0, ws_ypixel: 0)
        let directory = FileManager.default.fileExists(atPath: request.cwd) ? request.cwd : NSHomeDirectory()

        // Everything the child needs is prepared before forking; between fork and exec it may only
        // use async-signal-safe calls. forkpty makes the pty the child's controlling terminal.
        let argv0 = "-" + (request.shell as NSString).lastPathComponent
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(argv0), nil]
        var envp: [UnsafeMutablePointer<CChar>?] = request.environment.map { strdup($0) } + [nil]
        let executable = strdup(request.shell), cwd = strdup(directory)
        defer {
            for p in argv { free(p) }
            for p in envp { free(p) }
            free(executable); free(cwd)
        }
        var defaultAction = sigaction()
        defaultAction.__sigaction_u.__sa_handler = SIG_DFL
        sigemptyset(&defaultAction.sa_mask)
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)

        var master: Int32 = 0
        let pid = forkpty(&master, nil, nil, &size)
        if pid < 0 { return nil }
        if pid == 0 {
            var number: Int32 = 1
            while number < NSIG {
                if number != SIGKILL && number != SIGSTOP { _ = sigaction(number, &defaultAction, nil) }
                number += 1
            }
            _ = sigprocmask(SIG_SETMASK, &emptyMask, nil)
            _ = chdir(cwd)
            _ = execve(executable, &argv, &envp)
            _exit(127)
        }
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)

        let session = Session(id: request.id, pid: pid, master: master, cwd: directory, queue: queue)
        session.begin()
        return session
    }

    private func begin() {
        let reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        reader.resume()
        readSource = reader
        let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        watcher.setEventHandler { [weak self] in self?.processExited() }
        watcher.resume()
        exitSource = watcher
    }

    /// Reads everything available. Returns false once the pty is closed.
    @discardableResult
    private func drain() -> Bool {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(master, &buffer, buffer.count)
            if count > 0 {
                let chunk = Data(buffer[0..<count])
                remember(chunk)
                let frame = TerminalFrame.encode(.output, chunk)
                for client in clients { client.send(frame) }
            } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                return true
            } else {
                readSource?.cancel()
                readSource = nil
                return false
            }
        }
    }

    private func remember(_ chunk: Data) {
        ring.append(chunk)
        guard ring.count > TerminalServer.ringLimit else { return }
        ring.removeFirst(ring.count - TerminalServer.ringLimit)
        // Start on a line boundary so the replay does not open in the middle of an escape sequence.
        if let newline = ring.prefix(4096).firstIndex(of: 0x0A) { ring.removeSubrange(ring.startIndex...newline) }
    }

    func replay(to client: Connection) {
        var offset = ring.startIndex
        while offset < ring.endIndex {
            let end = min(offset + 60 * 1024, ring.endIndex)
            client.send(TerminalFrame.encode(.output, ring[offset..<end]))
            offset = end
        }
    }

    func write(_ data: Data) {
        let master = master
        inputQueue.async {
            var offset = 0
            data.withUnsafeBytes { raw in
                while offset < raw.count {
                    let n = Darwin.write(master, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 { offset += n; continue }
                    if n < 0 && (errno == EAGAIN || errno == EINTR) {
                        var p = pollfd(fd: master, events: Int16(POLLOUT), revents: 0)
                        poll(&p, 1, 200)
                        continue
                    }
                    return
                }
            }
        }
    }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0, !ended else { return }
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// Hangs up the shell's process group, and force-kills it if it does not leave.
    func terminate() {
        guard !ended else { return }
        killpg(pid, SIGHUP)
        let pid = pid
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.ended == false { killpg(pid, SIGKILL) }
        }
    }

    private func processExited() {
        guard !ended else { return }
        ended = true
        var status: Int32 = 0
        waitpid(pid, &status, WNOHANG)
        drain()
        readSource?.cancel()
        exitSource?.cancel()
        readSource = nil
        exitSource = nil
        close(master)
        let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        onExit?(self, code)
    }
}
