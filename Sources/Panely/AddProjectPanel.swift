import AppKit
import SwiftUI

struct FolderResult: Identifiable, Equatable {
    let path: String
    let name: String
    var id: String { path }

    var displayPath: String {
        let home = NSHomeDirectory()
        let p = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        return p.hasSuffix("/") ? p : p + "/"
    }
}

private struct FolderEntry {
    let path: String
    let name: String
    let lower: String
    let depth: Int
}

@MainActor
final class FolderSearch: ObservableObject {
    @Published private(set) var results: [FolderResult] = []
    @Published private(set) var root = URL(fileURLWithPath: NSHomeDirectory())
    private var index: [FolderEntry] = []
    private var query = ""
    private var scanID = 0

    nonisolated private static let skipped: Set<String> = [
        "Library", "Music", "Movies", "Pictures", "Applications", "node_modules", "DerivedData", "build", "Pods",
    ]
    nonisolated private static let maxDepth = 3
    nonisolated private static let maxEntries = 30_000

    func rescan(root newRoot: URL? = nil) {
        if let newRoot { root = newRoot }
        scanID += 1
        let id = scanID, root = root
        Task.detached(priority: .userInitiated) {
            let entries = Self.scan(root)
            await MainActor.run { [weak self] in
                guard let self, self.scanID == id else { return }
                self.index = entries
                self.update(query: self.query)
            }
        }
    }

    nonisolated private static func scan(_ root: URL) -> [FolderEntry] {
        var out: [FolderEntry] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true else { continue }
            let name = url.lastPathComponent
            if skipped.contains(name) || values?.isPackage == true { walker.skipDescendants(); continue }
            out.append(FolderEntry(path: url.path, name: name, lower: name.lowercased(), depth: walker.level))
            if walker.level >= maxDepth { walker.skipDescendants() }
            if out.count >= maxEntries { break }
        }
        return out
    }

    func update(query: String) {
        self.query = query
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            results = []
        } else if q.hasPrefix("/") || q.hasPrefix("~") {
            results = pathResults(q)
        } else if q.contains("/") {
            results = relativePathResults(q)
        } else {
            let ql = q.lowercased()
            results = index.filter { $0.lower.contains(ql) }
                .sorted {
                    let a = $0.lower.hasPrefix(ql) ? 0 : 1, b = $1.lower.hasPrefix(ql) ? 0 : 1
                    if a != b { return a < b }
                    if $0.depth != $1.depth { return $0.depth < $1.depth }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                .prefix(50)
                .map { FolderResult(path: $0.path, name: $0.name) }
        }
    }

    /// "Folder/sub/pa": the first part names an indexed folder, the rest is resolved inside it.
    private func relativePathResults(_ q: String) -> [FolderResult] {
        let parts = q.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let head = parts[0].lowercased()
        let rest = parts.dropFirst().joined(separator: "/")
        var found: [FolderResult] = []
        for entry in index.filter({ $0.lower == head }).sorted(by: { $0.depth < $1.depth }) {
            for r in pathResults(entry.path + "/" + rest) where !found.contains(r) { found.append(r) }
            if found.count >= 50 { break }
        }
        return Array(found.prefix(50))
    }

    private func pathResults(_ q: String) -> [FolderResult] {
        let expanded = (q as NSString).expandingTildeInPath
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let directory: String, prefix: String
        if q.hasSuffix("/") {
            directory = expanded; prefix = ""
        } else {
            directory = (expanded as NSString).deletingLastPathComponent
            prefix = (expanded as NSString).lastPathComponent.lowercased()
        }
        var found: [FolderResult] = []
        if !q.hasSuffix("/"), fm.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            found.append(FolderResult(path: expanded, name: (expanded as NSString).lastPathComponent))
        }
        let children = (try? fm.contentsOfDirectory(atPath: directory)) ?? []
        for name in children.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        where !name.hasPrefix(".") && name.lowercased().hasPrefix(prefix) {
            let full = (directory as NSString).appendingPathComponent(name)
            if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue, !found.contains(where: { $0.path == full }) {
                found.append(FolderResult(path: full, name: name))
            }
        }
        return Array(found.prefix(50))
    }
}

struct AddProjectPanel: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @StateObject private var search = FolderSearch()
    @State private var query = ""
    @State private var selected = 0
    @State private var sshMode = false
    @FocusState private var focused: Bool

    private var results: [FolderResult] { search.results }
    private var canAdd: Bool { results.indices.contains(selected) }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.25)
                .contentShape(Rectangle())
                .onTapGesture { workspace.showAddProject = false }
            VStack(spacing: 0) {
                if sshMode {
                    AddSSHProjectForm(workspace: workspace) { sshMode = false; focused = true }
                } else {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(p.dim)
                    TextField("Search folders or enter a path...", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 17)).foregroundStyle(p.text)
                        .focused($focused)
                        .onSubmit(add)
                        .onKeyPress(.downArrow) { move(1); return .handled }
                        .onKeyPress(.upArrow) { move(-1); return .handled }
                        .onKeyPress(.escape) { workspace.showAddProject = false; return .handled }
                }
                .padding(.horizontal, 16).frame(height: 52)
                Rectangle().fill(p.border).frame(height: 1)

                if results.isEmpty {
                    Text("No matching folders").font(.system(size: 15)).foregroundStyle(p.dim)
                        .frame(maxWidth: .infinity).frame(height: 96)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder").font(.system(size: 16)).foregroundStyle(p.dim)
                                        Text(r.name).font(.system(size: 15)).foregroundStyle(p.text).lineLimit(1)
                                        Text(r.displayPath).font(.system(size: 13)).foregroundStyle(p.dim).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 16).frame(height: 44)
                                    .background(i == selected ? p.selected : .clear)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selected = i; add() }
                                    .id(r.id)
                                }
                            }
                        }
                        .frame(height: min(CGFloat(results.count) * 44, 308))
                        .onChange(of: selected) { _, new in
                            if results.indices.contains(new) { proxy.scrollTo(results[new].id) }
                        }
                    }
                }

                Rectangle().fill(p.border).frame(height: 1)
                HStack(spacing: 8) {
                    Spacer()
                    footerButton("Add Project", icon: "plus", enabled: canAdd, action: add)
                    footerButton("Finder…", enabled: true) { chooseWithFinder() }
                    footerButton("SSH Server…", enabled: true) { sshMode = true }
                    footerButton("Search Location…", enabled: true) { chooseSearchLocation() }
                }
                .padding(10)
                }
            }
            .frame(width: 560)
            .background(p.sidebar)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
            .padding(.top, 60)
        }
        .onAppear {
            search.rescan()
            focused = true
        }
        .onChange(of: query) { _, new in
            search.update(query: new)
            selected = 0
        }
    }

    private func footerButton(_ title: String, icon: String? = nil, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let icon { Image(systemName: icon) }
            }
            .font(.system(size: 13))
            .foregroundStyle(enabled ? p.text : p.dim.opacity(0.6))
            .padding(.horizontal, 14).frame(height: 30)
            .background(p.selected.opacity(enabled ? 1 : 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func move(_ step: Int) {
        guard !results.isEmpty else { return }
        selected = min(results.count - 1, max(0, selected + step))
    }

    private func add() {
        guard canAdd else { return }
        workspace.addProject(at: URL(fileURLWithPath: results[selected].path))
    }

    private func chooseWithFinder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Project"
        if panel.runModal() == .OK, let url = panel.url { workspace.addProject(at: url) } else { focused = true }
    }

    private func chooseSearchLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Search Here"
        panel.directoryURL = search.root
        if panel.runModal() == .OK, let url = panel.url { search.rescan(root: url) }
        focused = true
    }
}
