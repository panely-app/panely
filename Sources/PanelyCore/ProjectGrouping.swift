import Foundation

public struct ProjectGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isCollapsed: Bool
    /// An SF Symbol name shown in front of the name; nil shows the default folder.
    public var icon: String?
    /// The name of one of the app's colors (the same set tabs use); nil uses the accent color.
    public var color: String?

    public init(id: UUID = UUID(), name: String, isCollapsed: Bool = false, icon: String? = nil, color: String? = nil) {
        self.id = id; self.name = name; self.isCollapsed = isCollapsed; self.icon = icon; self.color = color
    }

    private enum CodingKeys: String, CodingKey { case id, name, isCollapsed, icon, color }

    /// A missing `isCollapsed` means open, so older or hand-edited data still loads.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isCollapsed = try container.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        color = try container.decodeIfPresent(String.self, forKey: .color)
    }
}

/// Named groups of projects for the sidebar. A project belongs to at most one group. Projects are told apart by a
/// stable key (their folder, or `ssh://host/folder`), not by the id they get on each launch, so the groups survive a restart.
public struct ProjectGrouping: Codable, Equatable, Sendable {
    public private(set) var groups: [ProjectGroup] = []
    /// Project key to the group it is in; a project that is not here (or whose group is gone) is ungrouped.
    public private(set) var membership: [String: UUID] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case groups, membership }

    /// Missing parts load as empty: a damaged file must not make every group disappear without a trace.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groups = try container.decodeIfPresent([ProjectGroup].self, forKey: .groups) ?? []
        membership = try container.decodeIfPresent([String: UUID].self, forKey: .membership) ?? [:]
    }

    // MARK: Editing

    /// Adds a group named `base`, or `base 2`, `base 3`... when that name is taken. Returns its id.
    @discardableResult
    public mutating func addGroup(named base: String = "New Group") -> UUID {
        let taken = Set(groups.map(\.name))
        var name = base, number = 2
        while taken.contains(name) { name = "\(base) \(number)"; number += 1 }
        let group = ProjectGroup(name: name)
        groups.append(group)
        return group.id
    }

    /// A blank name is ignored, so a group never ends up without one.
    public mutating func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = trimmed
    }

    /// nil (or a blank name) goes back to the default icon.
    public mutating func setIcon(_ id: UUID, to icon: String?) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        groups[index].icon = trimmed?.isEmpty == false ? trimmed : nil
    }

    public mutating func setColor(_ id: UUID, to color: String?) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].color = color
    }

    public mutating func toggleCollapsed(_ id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].isCollapsed.toggle()
    }

    /// Deleting a group does not delete its projects; they become ungrouped.
    public mutating func delete(_ id: UUID) {
        groups.removeAll { $0.id == id }
        membership = membership.filter { $0.value != id }
    }

    /// `group` nil takes the project out of its group. An unknown group is ignored.
    public mutating func move(_ key: String, to group: UUID?) {
        guard let group else { membership[key] = nil; return }
        guard groups.contains(where: { $0.id == group }) else { return }
        membership[key] = group
    }

    public mutating func forget(_ key: String) { membership[key] = nil }

    public func group(of key: String) -> UUID? {
        membership[key].flatMap { id in groups.contains { $0.id == id } ? id : nil }
    }

    // MARK: Layout

    public struct Entry: Equatable, Sendable {
        public var key: String
        public var name: String
        public init(key: String, name: String) { self.key = key; self.name = name }
    }

    public struct Section: Equatable, Sendable {
        public var group: ProjectGroup
        public var keys: [String]
        /// Whether the projects are shown: not collapsed, or a search is on and this group has a match.
        public var isOpen: Bool
    }

    public struct Layout: Equatable, Sendable {
        public var groups: [Section]
        public var ungrouped: [String]
    }

    /// What the sidebar lists. Projects are sorted by name inside each group and among the ungrouped ones. With a
    /// search text only matching projects appear, and groups without a match are left out.
    public func layout(_ entries: [Entry], filter: String, ascending: Bool) -> Layout {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = entries
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted {
                let order = $0.name.localizedCompare($1.name)
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
        var byGroup: [UUID: [String]] = [:]
        var ungrouped: [String] = []
        for entry in sorted {
            if let id = group(of: entry.key) { byGroup[id, default: []].append(entry.key) } else { ungrouped.append(entry.key) }
        }
        let sections = groups.compactMap { group -> Section? in
            let keys = byGroup[group.id] ?? []
            if !query.isEmpty && keys.isEmpty { return nil }
            return Section(group: group, keys: keys, isOpen: !query.isEmpty || !group.isCollapsed)
        }
        return Layout(groups: sections, ungrouped: ungrouped)
    }
}
