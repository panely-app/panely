import AppKit
import PanelyCore
import SwiftUI

struct FileEntry: Identifiable, Hashable {
    let path: String
    let name: String
    let isDirectory: Bool
    var id: String { path }
}

/// Lazily loaded folder tree for the current project, shown in the right-hand panel.
@MainActor
final class FileExplorerModel: ObservableObject {
    private static let entryLimit = 2000

    @Published var isOpen = false
    @Published var showHidden = false { didSet { reload() } }
    @Published private(set) var root = ""
    /// The server the folder lives on; nil for a folder on this Mac.
    @Published private(set) var host: String?
    /// Why the top folder could not be listed (server unreachable, folder missing); nil when it could.
    @Published private(set) var failure: String?
    @Published private(set) var loadingCount = 0
    @Published private(set) var expanded: Set<String> = []
    @Published var selection: String?
    @Published private var listings: [String: [FileEntry]] = [:]
    @Published private(set) var truncated: Set<String> = []

    /// Rows currently visible, with their nesting depth.
    var rows: [(entry: FileEntry, depth: Int)] {
        var result: [(FileEntry, Int)] = []
        func walk(_ path: String, _ depth: Int) {
            for entry in listings[path] ?? [] {
                result.append((entry, depth))
                if entry.isDirectory, expanded.contains(entry.path) { walk(entry.path, depth + 1) }
            }
        }
        walk(root, 0)
        return result
    }

    func setRoot(_ path: String, host newHost: String? = nil) {
        guard path != root || newHost != host else { return }
        root = path
        host = newHost
        failure = nil
        expanded = []
        selection = nil
        listings = [:]
        truncated = []
        load(path)
    }

    func toggle(_ entry: FileEntry) {
        selection = entry.path
        guard entry.isDirectory else { return }
        if expanded.contains(entry.path) {
            expanded.remove(entry.path)
        } else {
            load(entry.path)
            expanded.insert(entry.path)
        }
    }

    /// Asks for a name and creates an empty file inside `directory`, then reveals it in the tree.
    func promptNewFile(in directory: String) {
        guard host == nil else { return }
        let alert = NSAlert()
        alert.messageText = "New File"
        alert.informativeText = "Create a file in \((directory as NSString).abbreviatingWithTildeInPath)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "filename.txt"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        do {
            try createFile(named: name, in: directory)
        } catch {
            let failure = NSAlert(error: error)
            failure.runModal()
        }
    }

    func createFile(named name: String, in directory: String) throws {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let path = (directory as NSString).appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: path) else { throw CocoaError(.fileWriteFileExists) }
        guard FileManager.default.createFile(atPath: path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        load(directory)
        if directory != root { expanded.insert(directory) }
        selection = path
    }

    func reload() {
        for path in [root] + Array(expanded) { load(path) }
    }

    private func load(_ path: String) {
        if let host { loadRemote(path, host: host); return }
        let url = URL(fileURLWithPath: path)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey],
            options: showHidden ? [] : [.skipsHiddenFiles]
        )) ?? []
        var entries = urls.map { u -> FileEntry in
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return FileEntry(path: u.path, name: u.lastPathComponent, isDirectory: isDir)
        }
        store(entries, for: path)
    }

    /// Folders first, then by name; long listings are cut off.
    private func store(_ unsorted: [FileEntry], for path: String) {
        var entries = unsorted
        entries.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        if entries.count > Self.entryLimit {
            entries = Array(entries.prefix(Self.entryLimit))
            truncated.insert(path)
        } else {
            truncated.remove(path)
        }
        listings[path] = entries
    }

    /// Asks the server in the background; the answer is dropped when the panel has moved on to another server.
    private func loadRemote(_ path: String, host: String) {
        let hidden = showHidden
        loadingCount += 1
        Task.detached {
            let result = Result { try RemoteFiles.list(host: host, path: path, showHidden: hidden) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loadingCount -= 1
                guard self.host == host else { return }
                switch result {
                case .success(let listing):
                    self.store(listing.entries.map { FileEntry(path: $0.path, name: $0.name, isDirectory: $0.isDirectory) }, for: path)
                    if path == self.root { self.failure = nil }
                case .failure(let error):
                    if path == self.root { self.failure = error.localizedDescription }
                }
            }
        }
    }
}

struct FileExplorerPanel: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: FileExplorerModel

    private struct Target: Equatable { var path: String; var host: String? }

    /// The folder the active terminal is in, so the panel follows `cd`, on the server for a server project.
    private var target: Target {
        let project = workspace.currentProject
        return Target(path: workspace.currentTab?.cwd ?? project.path, host: project.host)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Files").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                Text(workspace.currentProject.name).font(.system(size: 12)).foregroundStyle(p.faint)
                    .lineLimit(1).padding(.leading, 8)
                Spacer()
                if model.host == nil {
                    IconButton(systemName: "doc.badge.plus") { model.promptNewFile(in: model.root) }
                        .help("New File")
                }
                IconButton(systemName: model.showHidden ? "eye" : "eye.slash") { model.showHidden.toggle() }
                    .help(model.showHidden ? "Hide hidden files" : "Show hidden files")
                IconButton(systemName: "arrow.clockwise") { model.reload() }.help("Refresh")
                IconButton(systemName: "xmark") { model.isOpen = false }
            }
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 38)
            Rectangle().fill(p.border).frame(height: 1)

            let rows = model.rows
            if rows.isEmpty {
                Spacer()
                if let failure = model.failure {
                    Text(failure).font(.system(size: 12)).foregroundStyle(p.dim)
                        .multilineTextAlignment(.center).padding(.horizontal, 20)
                } else if model.loadingCount > 0 {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Empty folder").font(.system(size: 12)).foregroundStyle(p.dim)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.entry.id) { row in
                            FileRow(workspace: workspace, model: model, entry: row.entry, depth: row.depth)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .background(p.sidebar)
        .onChange(of: target, initial: true) { _, target in model.setRoot(target.path, host: target.host) }
    }
}

private struct FileRow: View {
    @Environment(\.palette) private var p
    let workspace: Workspace
    @ObservedObject var model: FileExplorerModel
    let entry: FileEntry
    let depth: Int
    @State private var hovering = false

    private var expanded: Bool { model.expanded.contains(entry.path) }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .foregroundStyle(p.faint)
                .frame(width: 12)
                .opacity(entry.isDirectory ? 1 : 0)
            Image(systemName: entry.isDirectory ? (expanded ? "folder.fill" : "folder") : "doc")
                .font(.system(size: 12))
                .foregroundStyle(entry.isDirectory ? p.accent : p.dim)
                .frame(width: 16)
            Text(entry.name).font(.system(size: 12)).foregroundStyle(p.text).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 8 + CGFloat(depth) * 14).padding(.trailing, 8)
        .frame(height: 24)
        .background(model.selection == entry.path ? p.selected : (hovering ? p.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            // ⌥ opens it in a tab of its own instead of next to the terminal.
            if !entry.isDirectory, model.host == nil { workspace.openFile(entry.path, placement: NSEvent.modifierFlags.contains(.option) ? .tab : .split) }
        }
        .onTapGesture { model.toggle(entry) }
        .contextMenu {
            if model.host == nil {
                if !entry.isDirectory {
                    Button("Open") { workspace.openFile(entry.path) }
                    Button("Open in New Tab") { workspace.openFile(entry.path, placement: .tab) }
                    Button("Open with Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: entry.path)) }
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                }
                Button("New File…") {
                    model.promptNewFile(in: entry.isDirectory ? entry.path : (entry.path as NSString).deletingLastPathComponent)
                }
                Divider()
            }
            Button("Insert Path in Terminal") { workspace.insertIntoTerminal(path: entry.path) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.path, forType: .string)
            }
        }
    }
}
