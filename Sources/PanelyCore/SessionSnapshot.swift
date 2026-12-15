import Foundation

public struct TabSnapshot: Codable, Equatable, Sendable {
    public var title: String
    public var customTitle: String?
    public var color: String?
    public var isPinned: Bool
    public var root: SplitNode
    public var focused: UUID
    /// Directory of the focused pane (what the status bar and git follow).
    public var cwd: String
    /// Directory each pane's shell was in, keyed by pane UUID string.
    public var paneDirectories: [String: String]

    public init(title: String, customTitle: String?, color: String?, isPinned: Bool, root: SplitNode,
                focused: UUID, cwd: String, paneDirectories: [String: String]) {
        self.title = title; self.customTitle = customTitle; self.color = color; self.isPinned = isPinned
        self.root = root; self.focused = focused; self.cwd = cwd; self.paneDirectories = paneDirectories
    }
}

public struct ProjectSnapshot: Codable, Equatable, Sendable {
    public var path: String
    public var selectedTab: Int?
    public var tabs: [TabSnapshot]

    public init(path: String, selectedTab: Int?, tabs: [TabSnapshot]) {
        self.path = path; self.selectedTab = selectedTab; self.tabs = tabs
    }
}

/// Tabs, splits and folders to bring back on the next launch. Running programs are not part of it.
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = SessionSnapshot.currentVersion
    public var selectedProject: String?
    public var projects: [ProjectSnapshot]

    public init(selectedProject: String?, projects: [ProjectSnapshot]) {
        self.selectedProject = selectedProject; self.projects = projects
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// nil for damaged data or a file written by an incompatible version.
    public static func decode(_ data: Data) -> SessionSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(SessionSnapshot.self, from: data),
              snapshot.version == currentVersion else { return nil }
        return snapshot
    }

    /// Repairs what can be repaired so a stale or hand-edited file cannot break startup:
    /// missing folders fall back, a focused pane that is gone is replaced, and any pane id that
    /// appears twice (which would make two views share one terminal) drops its tab.
    /// Projects whose key starts with `ssh://` live on another machine, so their folders are not checked here.
    public func sanitized(directoryExists: (String) -> Bool, fallbackDirectory: String) -> SessionSnapshot {
        var seen = Set<UUID>()
        func resolve(_ path: String, project: String) -> String {
            if directoryExists(path) { return path }
            return directoryExists(project) ? project : fallbackDirectory
        }
        var result = self
        result.projects = projects.map { project in
            var p = project
            let before = p.tabs
            p.tabs = before.compactMap { tab in
                let leaves = tab.root.leafIDs
                guard seen.isDisjoint(with: leaves), Set(leaves).count == leaves.count else { return nil }
                seen.formUnion(leaves)
                var t = tab
                let remote = project.path.hasPrefix("ssh://")
                t.cwd = remote ? tab.cwd : resolve(tab.cwd, project: project.path)
                if !leaves.contains(t.focused), let first = leaves.first { t.focused = first }
                let ids = Set(leaves.map(\.uuidString))
                t.paneDirectories = tab.paneDirectories.filter { ids.contains($0.key) }
                    .mapValues { remote ? $0 : resolve($0, project: project.path) }
                return t
            }
            if let selected = p.selectedTab, p.tabs.isEmpty || !p.tabs.indices.contains(selected) {
                p.selectedTab = p.tabs.isEmpty ? nil : 0
            }
            return p
        }
        return result
    }
}
