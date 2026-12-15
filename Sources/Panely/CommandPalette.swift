import PanelyCore
import SwiftUI

struct PaletteItem: Identifiable {
    enum Action {
        case run(() -> Void)
        case openSettings
    }

    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let action: Action
}

extension Workspace {
    /// Everything the palette can do. Themes (hundreds of them) only appear once something is typed.
    func paletteItems(query: String) -> [PaletteItem] {
        func act(_ id: String, _ title: String, _ icon: String, _ run: @escaping () -> Void) -> PaletteItem {
            PaletteItem(id: "action-\(id)", title: title, subtitle: "Command", icon: icon, action: .run(run))
        }
        var items: [PaletteItem] = [
            act("newtab", "New Tab", "plus") { [self] in newTab() },
            act("splitr", "Split Right", "rectangle.split.2x1") { [self] in split(.horizontal) },
            act("splitd", "Split Down", "rectangle.split.1x2") { [self] in split(.vertical) },
            act("closepane", "Close Pane", "xmark.square") { [self] in closeFocusedPane() },
            act("closetab", "Close Tab", "xmark") { [self] in closeSelectedTab() },
            act("sidebar", "Toggle Sidebar", "sidebar.left") { [self] in showSidebar.toggle() },
            act("files", "Toggle File Explorer", "sidebar.right") { [self] in explorer.isOpen.toggle() },
            act("changes", "Toggle Changes Panel", "arrow.up.arrow.down") { [self] in gitModel.showChanges.toggle() },
            act("composer", "Toggle Composer", "text.cursor") { [self] in toggleComposer() },
            act("find", "Find in Terminal", "magnifyingglass") { [self] in find(.showFindPanel) },
            act("fontup", "Increase Font Size", "textformat.size.larger") { [self] in adjustFontSize(1) },
            act("fontdown", "Decrease Font Size", "textformat.size.smaller") { [self] in adjustFontSize(-1) },
            act("fontreset", "Reset Font Size", "textformat.size") { [self] in adjustFontSize(nil) },
            act("addproject", "Add Project…", "folder.badge.plus") { [self] in addProject() },
            act("reloadthemes", "Reload Themes", "arrow.clockwise") { [self] in reloadThemes() },
            act("stopserver", "Stop Terminal Server…", "stop.circle") { [self] in stopTerminalServer() },
            PaletteItem(id: "action-settings", title: "Open Settings", subtitle: "Command", icon: "gearshape", action: .openSettings),
        ]
        for project in projects {
            items.append(PaletteItem(
                id: "project-\(project.id)", title: project.name,
                subtitle: project.host.map { "\($0):\(project.path)" } ?? (project.path as NSString).abbreviatingWithTildeInPath,
                icon: project.isRemote ? "network" : "folder",
                action: .run { [self] in selectProject(project.id) }
            ))
        }
        for project in projects {
            for tab in project.tabs {
                items.append(PaletteItem(
                    id: "tab-\(tab.id)", title: tab.displayTitle, subtitle: "Tab · \(project.name)", icon: "terminal",
                    action: .run { [self] in
                        selectProject(project.id)
                        selectTab(tab.id)
                    }
                ))
            }
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        for theme in themes {
            items.append(PaletteItem(
                id: "theme-\(theme.name)", title: "Theme: \(theme.name)", subtitle: theme.isDark ? "Dark theme" : "Light theme",
                icon: "paintpalette", action: .run { [self] in selectTheme(theme.name) }
            ))
        }
        return Array(FuzzyMatch.rank(items, query: query) { $0.title + " " + $0.subtitle }.prefix(40))
    }
}

struct CommandPalette: View {
    @Environment(\.palette) private var p
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var workspace: Workspace
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var items: [PaletteItem] { workspace.paletteItems(query: query) }

    var body: some View {
        let items = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.25)
                .contentShape(Rectangle())
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "command").font(.system(size: 16)).foregroundStyle(p.dim)
                    TextField("Type a command, project, tab or theme…", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 17)).foregroundStyle(p.text)
                        .focused($focused)
                        .onSubmit { run(items) }
                        .onKeyPress(.downArrow) { move(1, count: items.count); return .handled }
                        .onKeyPress(.upArrow) { move(-1, count: items.count); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                        .onChange(of: query) { _, _ in selected = 0 }
                }
                .padding(.horizontal, 16).frame(height: 52)
                Rectangle().fill(p.border).frame(height: 1)

                if items.isEmpty {
                    Text("Nothing matches").font(.system(size: 15)).foregroundStyle(p.dim)
                        .frame(maxWidth: .infinity).frame(height: 80)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                    HStack(spacing: 12) {
                                        Image(systemName: item.icon).font(.system(size: 14)).foregroundStyle(p.dim).frame(width: 20)
                                        Text(item.title).font(.system(size: 14)).foregroundStyle(p.text).lineLimit(1)
                                        Spacer(minLength: 8)
                                        Text(item.subtitle).font(.system(size: 12)).foregroundStyle(p.faint).lineLimit(1)
                                    }
                                    .padding(.horizontal, 16).frame(height: 38)
                                    .background(i == selected ? p.selected : .clear)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selected = i; run(items) }
                                    .id(item.id)
                                }
                            }
                        }
                        .frame(height: min(CGFloat(items.count) * 38, 380))
                        .onChange(of: selected) { _, new in
                            if items.indices.contains(new) { proxy.scrollTo(items[new].id) }
                        }
                    }
                }
            }
            .frame(width: 600)
            .background(p.background)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.border))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
            .padding(.top, 80)
        }
        .onAppear { focused = true }
    }

    private func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        selected = (selected + step + count) % count
    }

    private func close() {
        workspace.showPalette = false
        if let pane = workspace.currentTab?.focused {
            DispatchQueue.main.async { workspace.focusTerminal(pane) }
        }
    }

    private func run(_ items: [PaletteItem]) {
        guard items.indices.contains(selected) else { return }
        let item = items[selected]
        close()
        switch item.action {
        case .openSettings: openWindow(id: "settings")
        case .run(let action): DispatchQueue.main.async { action() }
        }
    }
}
