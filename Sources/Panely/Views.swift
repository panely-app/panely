import AppKit
import PanelyCore
import SwiftUI

/// Empty area that moves the window when dragged (double-click zooms), like a title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

struct VisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Expanded sidebar background: theme color over an optional translucent macOS material.
struct SidebarBackground: View {
    @Environment(\.palette) private var p
    let settings: AppSettings

    var body: some View {
        ZStack {
            if settings.sidebarVibrancy { VisualEffectView() }
            // With vibrancy the sidebar is the background color at (100 - level)% over the material;
            // without it, the raised surface color.
            if settings.sidebarVibrancy {
                p.background.opacity(1 - Double(settings.sidebarVibrancyLevel) / 100)
            } else {
                p.sidebar
            }
        }
    }
}

struct TerminalPane: NSViewRepresentable {
    let pane: UUID
    let workspace: Workspace
    func makeNSView(context: Context) -> NSView { workspace.terminal(for: pane) }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct SplitTreeView: View {
    @Environment(\.palette) private var p
    let node: SplitNode
    let workspace: Workspace

    var body: some View {
        switch node {
        case .leaf(let id):
            if let editor = workspace.editor(for: id) {
                EditorPaneView(workspace: workspace, pane: id, controller: editor)
            } else {
                TerminalPane(pane: id, workspace: workspace)
                    .padding(.leading, 10).padding(.top, 6)
                    .background(p.background)
            }
        case .split(let axis, let a, let b):
            if axis == .horizontal {
                HSplitView {
                    SplitTreeView(node: a, workspace: workspace)
                    SplitTreeView(node: b, workspace: workspace)
                }
            } else {
                VSplitView {
                    SplitTreeView(node: a, workspace: workspace)
                    SplitTreeView(node: b, workspace: workspace)
                }
            }
        }
    }
}

struct IconButton: View {
    @Environment(\.palette) private var p
    let systemName: String
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13))
                .foregroundStyle(enabled ? p.dim : p.dim.opacity(0.4))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    let width: CGFloat
    @State private var filter = ""
    @State private var ascending = true
    /// The group whose name is being edited.
    @State private var renamingGroup: UUID?
    /// Ids of the projects whose tab list is open, comma separated.
    @AppStorage("sidebarExpandedProjects") private var expandedRaw = ""
    @AppStorage("sidebarTabFilter") private var tabFilterRaw = TabFilter.all.rawValue

    private var tabFilter: TabFilter { TabFilter(rawValue: tabFilterRaw) ?? .all }

    private var filterChips: some View {
        HStack(spacing: 4) {
            ForEach(TabFilter.allCases, id: \.self) { item in
                let selected = item == tabFilter
                Button { tabFilterRaw = item.rawValue } label: {
                    Text(item.title).font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? p.text : p.dim)
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(selected ? p.selected : .clear)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
    }

    /// Every project's tabs that pass the tab filter, so you can see at a glance which ones are working or run an agent.
    @ViewBuilder
    private var filteredTabs: some View {
        let sections = workspace.projects.compactMap { project -> (project: Project, tabs: [Tab])? in
            guard filter.isEmpty || project.name.localizedCaseInsensitiveContains(filter) else { return nil }
            let tabs = project.tabs.filter {
                tabFilter.matches(agent: workspace.tabAgents.kinds[$0.id], working: workspace.workingTabs.contains($0.id))
            }
            return tabs.isEmpty ? nil : (project, tabs)
        }
        if sections.isEmpty {
            Text(tabFilter == .working ? "Nothing is working right now" : "No \(tabFilter.title) tabs")
                .font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 24)
        }
        ForEach(sections, id: \.project.id) { section in
            ProjectRow(project: section.project, selected: workspace.selectedProject == section.project.id,
                       action: { workspace.selectProject(section.project.id) })
            ForEach(section.tabs) { tab in
                SidebarTabRow(
                    workspace: workspace, tab: tab,
                    selected: section.project.id == workspace.selectedProject && tab.id == section.project.selectedTab,
                    project: section.project.id, agent: workspace.tabAgents.kinds[tab.id],
                    working: workspace.workingTabs.contains(tab.id)
                )
            }
        }
    }

    private func expandedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedRaw.split(separator: ",").contains(Substring(id.uuidString)) },
            set: { open in
                var ids = Set(expandedRaw.split(separator: ",").map(String.init))
                if open { ids.insert(id.uuidString) } else { ids.remove(id.uuidString) }
                expandedRaw = ids.sorted().joined(separator: ",")
            }
        )
    }

    private var layout: ProjectGrouping.Layout {
        let entries = workspace.projects.filter { !$0.isHome }.map { ProjectGrouping.Entry(key: $0.key, name: $0.name) }
        return workspace.grouping.layout(entries, filter: filter, ascending: ascending)
    }

    private func projectRow(key: String) -> some View {
        Group {
            if let project = workspace.projects.first(where: { $0.key == key }) {
                ProjectSection(workspace: workspace, subagents: workspace.subagents, project: project, expanded: expandedBinding(project.id))
                    .contextMenu {
                        IconMenu(current: project.icon, defaultTitle: "Default (letter)") { workspace.setProjectIcon(project.id, $0) }
                        ColorMenu(current: project.color) { workspace.setProjectColor(project.id, $0) }
                        Divider()
                        if !workspace.grouping.groups.isEmpty {
                            Menu("Move to Group") {
                                ForEach(workspace.grouping.groups) { group in
                                    Button(group.name) { workspace.moveProject(project.id, toGroup: group.id) }
                                }
                                if workspace.grouping.group(of: project.key) != nil {
                                    Divider()
                                    Button("Remove from Group") { workspace.moveProject(project.id, toGroup: nil) }
                                }
                            }
                        }
                        Button("Remove Project") { workspace.removeProject(project.id) }
                    }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Spacer()
                IconButton(systemName: "chevron.left", enabled: workspace.currentProject.tabs.count > 1) { workspace.cycleTab(-1) }
                IconButton(systemName: "chevron.right", enabled: workspace.currentProject.tabs.count > 1) { workspace.cycleTab(1) }
                IconButton(systemName: "sidebar.left") { workspace.showSidebar.toggle() }
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .background(WindowDragArea())

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(p.dim)
                    TextField("Filter projects", text: $filter)
                        .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(p.text)
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(p.selected).clipShape(RoundedRectangle(cornerRadius: 6))
                IconButton(systemName: "arrow.up.arrow.down") { ascending.toggle() }
            }
            .padding(.horizontal, 8).padding(.bottom, 8)

            filterChips

            ScrollView {
                VStack(spacing: 2) {
                    if tabFilter != .all {
                        filteredTabs
                    } else {
                    if let home = workspace.projects.first(where: { $0.isHome }) {
                        ProjectSection(workspace: workspace, subagents: workspace.subagents, project: home, expanded: expandedBinding(home.id))
                    }
                    let layout = self.layout
                    ForEach(layout.groups, id: \.group.id) { section in
                        ProjectGroupSection(workspace: workspace, section: section, renaming: $renamingGroup) {
                            ForEach(section.keys, id: \.self) { projectRow(key: $0) }
                        }
                    }
                    ForEach(layout.ungrouped, id: \.self) { projectRow(key: $0) }
                    Button { renamingGroup = workspace.addGroup() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 13))
                                .frame(width: 24, height: 24)
                                .background(p.selected)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            Text("New Group").font(.system(size: 13))
                            Spacer()
                        }
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { workspace.addProject() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 13))
                                .frame(width: 24, height: 24)
                                .background(p.selected)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            Text("Add Project").font(.system(size: 13))
                            Spacer()
                        }
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
            }
            // Dropping a project on the list itself (not on a group) takes it out of its group.
            .dropDestination(for: ProjectDragItem.self) { items, _ in
                guard let item = items.first else { return false }
                workspace.moveProject(item.id, toGroup: nil)
                return true
            }

            AgentUsageSlot(model: workspace.agentUsage)
        }
        .frame(width: width)
        .background(SidebarBackground(settings: workspace.settings))
        .onAppear {
            // First launch with this sidebar: show the current project's tabs.
            if expandedRaw.isEmpty { expandedBinding(workspace.selectedProject).wrappedValue = true }
        }
    }
}

struct ProjectAvatar: View {
    @Environment(\.palette) private var p
    let project: Project
    var ring = false

    private var color: Color {
        if let chosen = project.color { return Color(hex: chosen.hex) }
        return Theme.avatarPalette[abs(project.name.hashValue) % Theme.avatarPalette.count]
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(project.isHome ? p.accent : color)
            if project.isHome {
                Image(systemName: "house.fill").font(.system(size: 11)).foregroundStyle(p.accentForeground)
            } else if let icon = project.icon {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.black.opacity(0.75))
            } else if project.isRemote {
                Image(systemName: "network").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.black.opacity(0.75))
            } else {
                Text(project.name.prefix(1).uppercased())
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.black.opacity(0.75))
            }
        }
        .frame(width: 24, height: 24)
        .overlay {
            if ring { RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.85), lineWidth: 1.5).padding(-3) }
        }
    }
}

/// A project row with its open tabs underneath; the chevron folds the tab list away.
struct ProjectSection: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var subagents: SubagentModel
    let project: Project
    @Binding var expanded: Bool

    private var isCurrent: Bool { workspace.selectedProject == project.id }
    private var open: Bool { expanded && !project.tabs.isEmpty }
    private var agents: [SubagentRun] { subagents.running(in: project.id, projects: workspace.projects) }

    var body: some View {
        VStack(spacing: 2) {
            ProjectRow(
                project: project,
                selected: isCurrent && !open,
                expandable: !project.tabs.isEmpty,
                expanded: open,
                agents: agents.count,
                attention: !open && project.tabs.contains { $0.needsAttention },
                toggle: { expanded.toggle() }
            ) {
                workspace.selectProject(project.id)
                if !project.tabs.isEmpty { expanded = true }
            }
            .draggable(ProjectDragItem(id: project.id))
            if open {
                ForEach(project.tabs) { tab in
                    SidebarTabRow(
                        workspace: workspace, tab: tab,
                        selected: isCurrent && tab.id == project.selectedTab, project: project.id,
                        agents: agents.filter { SubagentMatcher.sameFolder($0.cwd, tab.cwd) }.count,
                        agent: workspace.tabAgents.kinds[tab.id],
                        working: workspace.workingTabs.contains(tab.id)
                    )
                }
                Button { workspace.newTab(in: project.id) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 11)).frame(width: 14)
                        Text("New Tab").font(.system(size: 12))
                        Spacer()
                    }
                    .foregroundStyle(p.dim)
                    .padding(.leading, 40).padding(.trailing, 6).frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct SidebarTabRow: View {
    @Environment(\.palette) private var p
    let workspace: Workspace
    let tab: Tab
    let selected: Bool
    let project: UUID
    /// Agents running in this tab's folder.
    var agents = 0
    /// The coding agent (Claude or Codex) running in this tab's shell, if any.
    var agent: AgentKind?
    /// A program in this tab is producing output right now.
    var working = false
    @State private var hovering = false

    private var accent: Color { tab.color.map { Color(hex: $0.hex) } ?? p.dim }

    var body: some View {
        HStack(spacing: 8) {
            TabGlyph(tab: tab, agent: agent, accent: accent, size: 11)
                .frame(width: 14)
            Text(tab.displayTitle).font(.system(size: 12)).foregroundStyle(selected ? p.text : p.dim).lineLimit(1)
            Spacer(minLength: 0)
            if working {
                ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 14, height: 14)
                    .help("Working")
            }
            if tab.hasUnsavedChanges { Circle().fill(p.dim).frame(width: 6, height: 6) }
            if agents > 0 { AgentBadge(count: agents) }
            if tab.needsAttention && !selected {
                Circle().fill(p.accent).frame(width: 7, height: 7)
            }
            if hovering || selected {
                Button { workspace.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.dim)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Tab")
            }
        }
        .padding(.leading, 40).padding(.trailing, 6).frame(height: 28)
        .background(selected ? p.selected : (hovering ? p.hover : .clear))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { workspace.selectTab(tab.id, in: project) }
        .onHover { hovering = $0 }
        .help(tab.displayTitle)
    }
}

struct ProjectRow: View {
    @Environment(\.palette) private var p
    let project: Project
    let selected: Bool
    var expandable = false
    var expanded = false
    /// Agents running in this project.
    var agents = 0
    /// A tab inside a folded project wants attention.
    var attention = false
    var toggle: () -> Void = {}
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProjectAvatar(project: project)
            Text(project.name).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
            Spacer()
            if agents > 0 { AgentBadge(count: agents) }
            if attention { Circle().fill(p.accent).frame(width: 7, height: 7) }
            if expandable {
                Button(action: toggle) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(p.dim)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Hide tabs" : "Show tabs")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(selected ? p.selected : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }
}

/// Where each project icon of the collapsed rail sits, so the hover card can be drawn beside it.
struct RailIconAnchorKey: PreferenceKey {
    static let defaultValue: [UUID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct CollapsedSidebar: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    /// The project whose icon the pointer is over; the parent shows its card.
    @Binding var hovered: UUID?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 10) {
                        Color.clear.frame(height: 2)
                        ForEach(workspace.projects) { project in
                            icon(for: project).id(project.id)
                        }
                        Button { workspace.addProject() } label: {
                            Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(p.dim)
                                .frame(width: 24, height: 24)
                                .background(p.selected)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .help("Add Project")
                        Color.clear.frame(height: 4)
                    }
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: workspace.selectedProject) { _, id in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                }
                .onAppear { proxy.scrollTo(workspace.selectedProject) }
            }
            Image(systemName: "globe").font(.system(size: 14)).foregroundStyle(p.dim)
                .frame(width: 32, height: 32)
                .background(p.selected)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.vertical, 8)
        }
        .frame(width: 48)
        .background(p.background)
        .onDisappear { hovered = nil }
    }

    private func icon(for project: Project) -> some View {
        Button { workspace.selectProject(project.id) } label: {
            ProjectAvatar(project: project, ring: workspace.selectedProject == project.id)
                .overlay(alignment: .topTrailing) {
                    if workspace.selectedProject != project.id && project.tabs.contains(where: { $0.needsAttention }) {
                        Circle().fill(p.accent).frame(width: 7, height: 7).offset(x: 3, y: -3)
                    }
                }
                .padding(4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: RailIconAnchorKey.self, value: .bounds) { [project.id: $0] }
        .onHover { inside in
            if inside { hovered = project.id } else if hovered == project.id { hovered = nil }
        }
        .contextMenu {
            if !project.isHome {
                IconMenu(current: project.icon, defaultTitle: "Default (letter)") { workspace.setProjectIcon(project.id, $0) }
                ColorMenu(current: project.color) { workspace.setProjectColor(project.id, $0) }
                Divider()
                Button("Remove Project") { workspace.removeProject(project.id) }
            }
        }
    }
}

/// The card shown beside a collapsed-rail icon: the project's name, where it lives and its tabs.
struct ProjectFlyout: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var subagents: SubagentModel
    let project: Project

    static let maxTabs = 8

    private var location: String {
        if let host = project.host { return "\(host):\(project.path)" }
        return (project.path as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        let running = subagents.running(in: project.id, projects: workspace.projects).count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProjectAvatar(project: project)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.isHome ? "Home" : project.name)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(location).font(.system(size: 11)).foregroundStyle(p.dim)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            if project.tabs.isEmpty && running == 0 {
                Text("No open tabs").font(.system(size: 11)).foregroundStyle(p.faint)
            } else {
                Rectangle().fill(p.border).frame(height: 1)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(project.tabs.prefix(Self.maxTabs)) { tab in
                        HStack(spacing: 7) {
                            TabGlyph(tab: tab, agent: workspace.tabAgents.kinds[tab.id],
                                     accent: tab.color.map { Color(hex: $0.hex) } ?? p.dim, size: 11)
                            Text(tab.displayTitle).font(.system(size: 12))
                                .foregroundStyle(tab.id == project.selectedTab ? p.text : p.dim).lineLimit(1)
                            Spacer(minLength: 8)
                            if workspace.workingTabs.contains(tab.id) {
                                ProgressView().controlSize(.small).scaleEffect(0.5).frame(width: 12, height: 12)
                            } else if tab.needsAttention {
                                Circle().fill(p.accent).frame(width: 6, height: 6)
                            }
                        }
                    }
                    if project.tabs.count > Self.maxTabs {
                        Text("+\(project.tabs.count - Self.maxTabs) more").font(.system(size: 11)).foregroundStyle(p.faint)
                    }
                    if running > 0 {
                        HStack(spacing: 6) {
                            AgentBadge(count: running)
                            Text(running == 1 ? "subagent running" : "subagents running")
                                .font(.system(size: 11)).foregroundStyle(p.dim)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 240, alignment: .leading)
        .background(p.selected)
        .background(.ultraThickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
    }
}

// MARK: Tab bar

struct TabItem: View {
    @Environment(\.palette) private var p
    let workspace: Workspace
    let tab: Tab
    let selected: Bool
    var agent: AgentKind?
    @State private var hovering = false
    @State private var renaming = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    private var accent: Color { tab.color.map { Color(hex: $0.hex) } ?? p.dim }

    var body: some View {
        HStack(spacing: 7) {
            TabGlyph(tab: tab, agent: agent, accent: accent, size: 12)
                .overlay(alignment: .topTrailing) {
                    if tab.needsAttention && !selected {
                        Circle().fill(p.accent).frame(width: 7, height: 7).offset(x: 4, y: -3)
                    }
                }
            if !tab.isPinned {
                if renaming {
                    TextField("Tab name", text: $draftName)
                        .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(p.text)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renaming = false }
                        .onChange(of: nameFocused) { _, focused in if !focused && renaming { commitRename() } }
                } else {
                    Text(tab.displayTitle).font(.system(size: 12)).foregroundStyle(selected ? p.text : p.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                if tab.hasUnsavedChanges && !hovering {
                    Circle().fill(p.dim).frame(width: 7, height: 7)
                }
                if (selected || hovering) && !renaming {
                    Button { workspace.closeTab(tab.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.dim)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, tab.isPinned ? 0 : 12)
        .frame(width: tab.isPinned ? 44 : 210, height: 38)
        .frame(maxWidth: tab.isPinned ? 44 : 210)
        .background(selected ? p.selected : Color.clear)
        .overlay(alignment: .top) {
            if let color = tab.color { Rectangle().fill(Color(hex: color.hex)).frame(height: 2) }
        }
        .overlay(alignment: .trailing) { Rectangle().fill(p.border).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { workspace.selectTab(tab.id) }
        .onHover { hovering = $0 }
        .help(tab.displayTitle)
        .contextMenu { menu }
    }

    private func commitRename() {
        workspace.renameTab(tab.id, to: draftName)
        renaming = false
    }

    @ViewBuilder
    private var menu: some View {
        let id = tab.id
        Button("New Tab to the Left") { workspace.newTab(beside: id, side: .left) }
        Button("New Tab to the Right") { workspace.newTab(beside: id, side: .right) }
        Divider()
        Button("Rename Tab") {
            draftName = tab.customTitle ?? tab.displayTitle
            workspace.selectTab(id)
            renaming = true
            DispatchQueue.main.async { nameFocused = true }
        }
        .disabled(tab.isPinned)
        Menu("Color") {
            Button { workspace.setTabColor(id, nil) } label: {
                if tab.color == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
            }
            Divider()
            ForEach(TabColor.allCases) { color in
                Button { workspace.setTabColor(id, color) } label: {
                    if tab.color == color { Label(color.name, systemImage: "checkmark") } else { Text(color.name) }
                }
            }
        }
        Divider()
        Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { workspace.togglePin(id) }
        Divider()
        Button("Close Tab") { workspace.closeTab(id) }
            .keyboardShortcut("w", modifiers: [.command, .shift])
        Button("Close Other Tabs") { workspace.closeTabs(.others, of: id) }
            .disabled(workspace.closableTabs(.others, of: id).isEmpty)
        Button("Close Tabs to the Left") { workspace.closeTabs(.left, of: id) }
            .disabled(workspace.closableTabs(.left, of: id).isEmpty)
        Button("Close Tabs to the Right") { workspace.closeTabs(.right, of: id) }
            .disabled(workspace.closableTabs(.right, of: id).isEmpty)
    }
}

struct TabBar: View {
    @Environment(\.palette) private var p
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: 0) {
            if !workspace.settings.expandSidebar {
                HStack(spacing: 2) {
                    IconButton(systemName: "chevron.left", enabled: workspace.currentProject.tabs.count > 1) { workspace.cycleTab(-1) }
                    IconButton(systemName: "chevron.right", enabled: workspace.currentProject.tabs.count > 1) { workspace.cycleTab(1) }
                    IconButton(systemName: "sidebar.left") { workspace.showSidebar.toggle() }
                }
                .padding(.leading, 76).padding(.trailing, 8)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(workspace.currentProject.tabs) { tab in
                        TabItem(
                            workspace: workspace, tab: tab, selected: tab.id == workspace.currentProject.selectedTab,
                            agent: workspace.tabAgents.kinds[tab.id]
                        )
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) { EmptyView() }
            IconButton(systemName: "plus") { workspace.newTab() }.padding(.horizontal, 6)
            Spacer(minLength: 0)
            if !workspace.currentProject.isRemote { OpenWithButton(project: workspace.currentTab?.cwd ?? workspace.currentProject.path) }
            IconButton(systemName: "gearshape") { openWindow(id: "settings") }.padding(.trailing, 8)
        }
        .frame(height: 38)
        .background(ZStack { p.chrome; WindowDragArea() })
        .overlay(alignment: .bottom) { Rectangle().fill(p.border).frame(height: 1).allowsHitTesting(false) }
    }
}

// MARK: Root

struct SidebarDivider: View {
    @Environment(\.palette) private var p
    @Binding var width: Double
    var range = AppSettings.sidebarWidthRange
    /// True for a panel on the right edge: dragging left makes it wider.
    var growsLeft = false
    let onCommit: () -> Void
    @State private var startWidth: Double?

    var body: some View {
        Rectangle().fill(p.border).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 8).contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = startWidth ?? width
                                startWidth = start
                                let delta = growsLeft ? -drag.translation.width : drag.translation.width
                                width = min(Double(range.upperBound), max(Double(range.lowerBound), start + delta))
                            }
                            .onEnded { _ in
                                startWidth = nil
                                onCommit()
                            }
                    )
            }
    }
}

struct ContentView: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @State private var sidebarWidth: Double = 200
    @State private var hoveredRailProject: UUID?

    private var terminalArea: some View {
        WorkArea(workspace: workspace, git: workspace.gitModel, composer: workspace.composer, explorer: workspace.explorer)
    }

    var body: some View {
        Group {
            if workspace.settings.expandSidebar {
                // Sidebar spans the full height; the tab bar sits to its right.
                HStack(spacing: 0) {
                    SidebarView(workspace: workspace, width: CGFloat(sidebarWidth))
                    SidebarDivider(width: $sidebarWidth) { workspace.settings.sidebarWidth = Int(sidebarWidth) }
                    VStack(spacing: 0) {
                        TabBar(workspace: workspace)
                        terminalArea
                    }
                }
            } else {
                // Collapsed: the tab bar spans the full width, the icon rail sits below it.
                VStack(spacing: 0) {
                    TabBar(workspace: workspace)
                    HStack(spacing: 0) {
                        if workspace.settings.collapsedSidebarStyle == .icons {
                            CollapsedSidebar(workspace: workspace, hovered: $hoveredRailProject)
                            Rectangle().fill(p.border).frame(width: 1)
                        }
                        terminalArea
                    }
                    .overlayPreferenceValue(RailIconAnchorKey.self) { anchors in
                        GeometryReader { geo in
                            if let id = hoveredRailProject, let anchor = anchors[id],
                               let project = workspace.projects.first(where: { $0.id == id }) {
                                let icon = geo[anchor]
                                let shown = min(project.tabs.count, ProjectFlyout.maxTabs)
                                let estimate = 70 + CGFloat(shown) * 21
                                let top = max(6, min(icon.minY - 6, geo.size.height - estimate - 6))
                                ProjectFlyout(workspace: workspace, subagents: workspace.subagents, project: project)
                                    .fixedSize()
                                    .offset(x: icon.maxX + 10, y: top)
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }
                        }
                        .animation(.easeOut(duration: 0.12), value: hoveredRailProject)
                    }
                }
            }
        }
        .background(p.chrome)
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(workspace.theme.isDark ? .dark : .light)
        .overlay {
            if workspace.showAddProject { AddProjectPanel(workspace: workspace) }
            if workspace.showPalette { CommandPalette(workspace: workspace) }
        }
        .onAppear { sidebarWidth = Double(workspace.settings.sidebarWidth) }
        .onChange(of: workspace.settings.sidebarWidth) { _, new in sidebarWidth = Double(new) }
    }
}
