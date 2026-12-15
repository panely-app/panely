import AppKit
import PanelyCore
import SwiftTerm

enum TerminalServerLocation {
    static var socketPath: String {
        let preferred = SettingsStore.url.deletingLastPathComponent().appendingPathComponent("terminals.sock").path
        // Unix socket paths are limited to about 100 bytes.
        return preferred.utf8.count < 100 ? preferred : "/tmp/panely-\(getuid()).sock"
    }

    static var executable: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PanelyTerminalServer")
    }

    /// After an update the running server may still be the old build. With no terminals open it is
    /// replaced right away; otherwise `outdatedWithTerminals` reports how many would end.
    static func replaceOutdatedServerIfIdle() -> Int? {
        guard let executable, let sessions = TerminalControl.sessions(socketPath: socketPath) else { return nil }
        let build = TerminalControl.serverBuild(socketPath: socketPath)
        let outdated = build.map { $0.isOutdated(comparedTo: executable.path) } ?? true
        guard outdated else { return nil }
        guard sessions.isEmpty else { return sessions.count }
        TerminalControl.shutdown(socketPath: socketPath)
        for _ in 0..<40 where TerminalControl.sessions(socketPath: socketPath) != nil { usleep(50_000) }
        ensureRunning()
        return nil
    }

    /// Makes sure the server is up. Returns false when it cannot be started.
    @discardableResult
    static func ensureRunning() -> Bool {
        guard let executable else { return false }
        try? FileManager.default.createDirectory(
            at: SettingsStore.url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        return TerminalServerLauncher.ensureRunning(socketPath: socketPath, executable: executable)
    }
}

@MainActor
protocol RemoteTerminalDelegate: AnyObject {
    func remoteTerminal(_ view: RemoteTerminalView, titleChanged title: String)
    func remoteTerminal(_ view: RemoteTerminalView, directoryChanged directory: String?)
    func remoteTerminalBell(_ view: RemoteTerminalView)
    func remoteTerminalEnded(_ view: RemoteTerminalView)
}

/// A terminal whose shell lives in the terminal server, so it survives the app quitting.
final class RemoteTerminalView: TerminalView, TerminalViewDelegate {
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes(Self.dropTypes)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(for: sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(for: sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { insertDropped(sender) }

    weak var host: RemoteTerminalDelegate?
    private(set) var shellPid: pid_t = 0
    private var lastInput = Date.distantPast
    private var lastStreamedOutput = Date.distantPast
    /// Output is arriving that you did not just cause by typing: a program is working (a build, an agent answering).
    /// Echo of your own keystrokes does not count, nor does the replay of old output after a reconnect.
    var isStreaming: Bool { Date().timeIntervalSince(lastStreamedOutput) < 2 }
    private var client: TerminalSessionClient?
    private var sessionID = ""
    private var cwd = ""
    /// Typed into the shell once, when its session is first created (to log in to a server).
    var startupCommand: String?
    private var shell = "/bin/zsh"
    private var wanted = false
    /// The emulator answers queries found in replayed history (cursor position and the like);
    /// those answers must not reach the shell as typed input.
    private var ignoreInputUntil: Date?
    private var replaying = false

    /// Folders a relative path printed in the output is looked up in (the shell's folder, then the project's).
    /// Empty for a project on a server, whose files are not on this Mac.
    let linkRoots = LinkRoots()

    override init(frame: CGRect) {
        super.init(frame: frame)
        terminalDelegate = self
        // A folder such as `store/out/en/` has no dot, so SwiftTerm only links it when it is known to exist.
        let roots = linkRoots
        implicitPathValidator = { TerminalLinkResolver.resolve($0, roots: roots.value) != nil }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Attaches to the session `id`, creating it in `cwd` if the server does not have it.
    func attach(sessionID: String, cwd: String, shell: String) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.shell = shell
        wanted = true
        if frame.width > 0 { connect() }
        // A view that is never laid out (hidden tab) still gets its session started.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connect() }
    }

    private func connect() {
        guard wanted, client == nil else { return }
        guard let client = TerminalSessionClient(socketPath: TerminalServerLocation.socketPath) else {
            feed(text: "\r\n[Could not reach the terminal server]\r\n")
            wanted = false
            return
        }
        self.client = client
        let size = terminalDimensions
        let request = OpenRequest(
            id: sessionID, cwd: cwd, shell: shell, cols: size.cols, rows: size.rows,
            environment: TerminalServerLauncher.shellEnvironment(base: ProcessInfo.processInfo.environment)
        )
        client.open(request) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    private func handle(_ event: TerminalSessionClient.Event) {
        switch event {
        case .opened(let pid, let created):
            shellPid = pid
            replaying = !created
            if created, let command = startupCommand {
                startupCommand = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.client?.sendInput(Array((command + "\n").utf8))
                }
            }
        case .live:
            replaying = false
            ignoreInputUntil = Date().addingTimeInterval(0.3)
        case .output(let data):
            if !replaying, Date().timeIntervalSince(lastInput) > 0.3 { lastStreamedOutput = Date() }
            feed(byteArray: ArraySlice(data))
        case .exited:
            wanted = false
            client = nil
            host?.remoteTerminalEnded(self)
        case .failed(let message):
            wanted = false
            client = nil
            feed(text: "\r\n[\(message)]\r\n")
        case .disconnected:
            wanted = false
            client = nil
            feed(text: "\r\n[Terminal server stopped]\r\n")
        }
    }

    /// Ends the shell for good (closing a pane); detaching alone would leave it running.
    /// Drops the connection so the view can be freed; the session keeps running on the server, and a new view
    /// attached to the same id replays what it saved.
    func detach() {
        wanted = false
        client?.close()
        client = nil
    }

    func endSession() {
        wanted = false
        client?.endSession()
        client?.close()
        client = nil
        let id = sessionID
        DispatchQueue.global().async { TerminalControl.end(sessionIDs: [id], socketPath: TerminalServerLocation.socketPath) }
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if client == nil { connect() } else { client?.resize(cols: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        host?.remoteTerminal(self, titleChanged: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        host?.remoteTerminal(self, directoryChanged: directory)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if replaying { return }
        lastInput = Date()
        if let until = ignoreInputUntil {
            if Date() < until { return }
            ignoreInputUntil = nil
        }
        client?.sendInput(data)
    }

    func scrolled(source: TerminalView, position: Double) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        TerminalLink.open(link, roots: linkRoots.value)
    }

    func bell(source: TerminalView) {
        if let host { host.remoteTerminalBell(self) } else { NSSound.beep() }
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        NSPasteboard.general.string(forType: .string)?.data(using: .utf8)
    }
}

/// The folders a terminal looks relative paths up in. The link check runs on SwiftTerm's side and may run on any
/// thread, while the folders are kept up to date on the main thread, so the value sits behind a lock.
final class LinkRoots: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String] = []

    var value: [String] {
        get { lock.lock(); defer { lock.unlock() }; return roots }
        set { lock.lock(); roots = newValue; lock.unlock() }
    }

    /// The shell's own folder first, then the project's.
    func update(directory: String?, project: String) {
        var folders: [String] = []
        for folder in [directory, project].compactMap({ $0 }) where !folders.contains(folder) { folders.append(folder) }
        value = folders
    }
}
