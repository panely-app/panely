import CoreServices
import Foundation

/// Calls `handler` (debounced by FSEvents latency) when the work tree or the git metadata that
/// affects status changes: HEAD, index, refs, packed-refs, config.
public final class RepositoryWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let info: GitRepositoryInfo
    private let handler: @Sendable () -> Void
    private let queue = DispatchQueue(label: "panely.repository-watcher")

    public init?(info: GitRepositoryInfo, latency: TimeInterval = 0.8, handler: @escaping @Sendable () -> Void) {
        self.info = info
        self.handler = handler
        var paths = [info.root]
        if !(info.gitDir == info.root || info.gitDir.hasPrefix(info.root + "/")) { paths.append(info.gitDir) }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, contextInfo, count, eventPaths, _, _ in
            guard let contextInfo else { return }
            let watcher = Unmanaged<RepositoryWatcher>.fromOpaque(contextInfo).takeUnretainedValue()
            let list = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            watcher.handle(Array(list.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
            self.stream = nil
            return nil
        }
    }

    deinit { stop() }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func handle(_ paths: [String]) {
        if paths.contains(where: { Self.isRelevant($0, root: info.root, gitDir: info.gitDir) }) { handler() }
    }

    /// Work tree changes count; inside the git dir only status-affecting metadata does.
    public static func isRelevant(_ path: String, root: String, gitDir: String) -> Bool {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        if path == gitDir { return false }
        if path.hasPrefix(gitDir + "/") {
            let relative = path.dropFirst(gitDir.count + 1)
            let first = relative.split(separator: "/").first.map(String.init) ?? ""
            return ["HEAD", "index", "config", "packed-refs", "refs"].contains(first)
        }
        return path == root || path.hasPrefix(root + "/")
    }
}
