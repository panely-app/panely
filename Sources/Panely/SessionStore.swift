import AppKit
import Darwin
import Foundation
import PanelyCore

enum SessionStore {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Panely/session.json")
    }

    static func load() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SessionSnapshot.decode(data)
    }

    static func save(_ snapshot: SessionSnapshot) {
        guard let data = try? snapshot.encoded() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

enum ProcessDirectory {
    /// Current working directory of a running process, read from the kernel. Works for any shell,
    /// with or without shell integration.
    static func of(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }
}

enum TerminalLink {
    private static let schemes: Set<String> = ["http", "https", "file", "mailto", "ftp", "ssh", "sftp"]
    /// Opens a file in Panely's editor; returns false when it cannot (the file then goes to Finder's default app).
    nonisolated(unsafe) static var openInEditor: ((String, Int?, Int?) -> Bool)?
    /// How a URL or folder is handed to the system; replaceable so a test can see what a click would open.
    nonisolated(unsafe) static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Opens a Cmd+clicked link. Real URLs open as they are; anything else is a file path, looked up in `roots`
    /// (the shell's folder, then the project's; never the app's) with a trailing `:line[:col]` split off. Text
    /// files open in the editor and folders in Finder. Text that only looks like a URL (`foo:bar`) or a path
    /// that doesn't exist is ignored instead of handing it to Finder, which answers with error -50.
    static func open(_ link: String, roots: [String]) {
        if let url = URL(string: link), let scheme = url.scheme?.lowercased(), schemes.contains(scheme) {
            openURL(url)
            return
        }
        guard let target = TerminalLinkResolver.resolve(link, roots: roots) else { NSSound.beep(); return }
        if !target.isDirectory, openInEditor?(target.path, target.line, target.column) == true { return }
        openURL(URL(fileURLWithPath: target.path))
    }
}
