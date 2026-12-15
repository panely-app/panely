import PanelyCore
import SwiftUI
import UniformTypeIdentifiers

/// What a project row carries while it is dragged to a group. A private data type rather than text, so dropping
/// it on a terminal does not paste anything.
struct ProjectDragItem: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// A named, collapsible group of projects in the sidebar. Dropping a project anywhere on it adds the project.
struct ProjectGroupSection<Rows: View>: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    let section: ProjectGrouping.Section
    @Binding var renaming: UUID?
    @ViewBuilder var rows: () -> Rows
    @State private var targeted = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var group: ProjectGroup { section.group }
    private var tint: Color { group.color.flatMap(TabColor.init(rawValue:)).map { Color(hex: $0.hex) } ?? p.accent }
    private var isRenaming: Bool { renaming == group.id }

    var body: some View {
        VStack(spacing: 2) {
            header
            if section.isOpen {
                if section.keys.isEmpty {
                    Text("Drop projects here").font(.system(size: 12)).foregroundStyle(p.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 34).padding(.vertical, 6)
                } else {
                    rows().padding(.leading, 18)
                }
            }
        }
        .padding(.vertical, 2)
        .background(targeted ? p.accent.opacity(0.14) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .dropDestination(for: ProjectDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            workspace.moveProject(item.id, toGroup: group.id)
            return true
        } isTargeted: { targeted = $0 }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: section.isOpen ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(p.dim).frame(width: 14)
            Image(systemName: group.icon ?? "folder").font(.system(size: 14)).foregroundStyle(tint).frame(width: 20)
            if isRenaming {
                TextField("Group name", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                    .focused($nameFocused)
                    .onSubmit(commit)
                    .onExitCommand { renaming = nil }
                    .onChange(of: nameFocused) { _, focused in if !focused && isRenaming { commit() } }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(count).font(.system(size: 11)).foregroundStyle(p.dim)
                }
            }
            Spacer(minLength: 0)
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(p.dim)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Group options")
        }
        .padding(.horizontal, 6).frame(height: 40)
        .contentShape(Rectangle())
        .onTapGesture { if !isRenaming { workspace.grouping.toggleCollapsed(group.id) } }
        .contextMenu { menuItems }
        .onAppear { if isRenaming { beginRenaming() } }
        .onChange(of: renaming) { _, id in if id == group.id { beginRenaming() } }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Rename") { renaming = group.id }
        IconMenu(current: group.icon) { workspace.grouping.setIcon(group.id, to: $0) }
        ColorMenu(current: group.color.flatMap(TabColor.init(rawValue:))) { workspace.grouping.setColor(group.id, to: $0?.rawValue) }
        Button("Delete Group", role: .destructive) { workspace.grouping.delete(group.id) }
    }

    private var count: String {
        switch section.keys.count {
        case 0: return "Empty"
        case 1: return "1 project"
        case let n: return "\(n) projects"
        }
    }

    private func beginRenaming() {
        draft = group.name
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commit() {
        workspace.grouping.rename(group.id, to: draft)
        renaming = nil
    }
}
