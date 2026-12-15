import PanelyCore
import SwiftUI

private func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }
private func directory(_ path: String) -> String {
    let d = (path as NSString).deletingLastPathComponent
    return d.isEmpty ? "" : d + "/"
}

// MARK: Work area

/// Terminal, optional diff overlay, optional changes panel and the status bar.
struct WorkArea: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var git: GitModel
    @ObservedObject var composer: ComposerModel
    @ObservedObject var explorer: FileExplorerModel
    @AppStorage("fileExplorerWidth") private var savedExplorerWidth = 280.0
    @State private var explorerWidth = 280.0
    @AppStorage("sourceControlWidth") private var savedChangesWidth = 360.0
    @State private var changesWidth = 360.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack {
                    if let tab = workspace.currentTab {
                        SplitTreeView(node: tab.root, workspace: workspace).id(tab.id)
                    } else {
                        p.background
                    }
                    if let target = git.diffTarget {
                        DiffView(git: git, workspace: workspace, target: target)
                    }
                }
                if git.showChanges {
                    SidebarDivider(width: $changesWidth, range: 280...800, growsLeft: true) {
                        savedChangesWidth = changesWidth
                    }
                    SourceControlPanel(git: git, workspace: workspace).frame(width: CGFloat(changesWidth))
                }
                if workspace.explorer.isOpen {
                    SidebarDivider(width: $explorerWidth, range: 200...700, growsLeft: true) {
                        savedExplorerWidth = explorerWidth
                    }
                    FileExplorerPanel(workspace: workspace, model: workspace.explorer).frame(width: CGFloat(explorerWidth))
                }
            }
            if composer.isOpen { ComposerPanel(workspace: workspace, composer: composer) }
            if workspace.settings.showStatusBar { StatusBar(workspace: workspace, git: git, explorer: explorer) }
        }
        .onAppear {
            explorerWidth = min(700, max(200, savedExplorerWidth))
            changesWidth = min(800, max(280, savedChangesWidth))
        }
        .alert("Git", isPresented: Binding(
            get: { git.errorMessage != nil },
            set: { if !$0 { git.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(git.errorMessage ?? "")
        }
    }
}

// MARK: Status bar

struct StatusBar: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var git: GitModel
    @ObservedObject var explorer: FileExplorerModel
    @State private var showBranches = false

    private var path: String {
        let value = workspace.currentTab?.cwd ?? workspace.currentProject.path
        if let host = workspace.currentProject.host { return "\(host):\(value)" }
        let home = NSHomeDirectory()
        return value.hasPrefix(home) ? "~" + value.dropFirst(home.count) : value
    }

    var body: some View {
        HStack(spacing: 14) {
            Label(path, systemImage: workspace.currentProject.isRemote ? "network" : "folder")
            if let summary = git.summary {
                Button { showBranches.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(summary.branch ?? "detached")
                        if summary.ahead > 0 { Text("↑\(summary.ahead)") }
                        if summary.behind > 0 { Text("↓\(summary.behind)") }
                    }
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showBranches, arrowEdge: .top) {
                    BranchPanel(git: git, isPresented: $showBranches)
                }
                Button { git.showChanges.toggle() } label: {
                    Label(summary.changeCount == 1 ? "1 Change" : "\(summary.changeCount) Changes", systemImage: "arrow.up.arrow.down")
                        .foregroundStyle(git.showChanges ? p.accent : p.dim)
                }
                .buttonStyle(.plain)
            }
            AgentsChip(model: workspace.subagents, workspace: workspace)
            Spacer()
            Button { explorer.isOpen.toggle() } label: {
                Label("Files", systemImage: "sidebar.right").foregroundStyle(explorer.isOpen ? p.accent : p.dim)
            }
            .buttonStyle(.plain)
            if git.busy { ProgressView().controlSize(.small).scaleEffect(0.7) }
        }
        .labelStyle(.titleAndIcon)
        .font(.system(size: 11))
        .foregroundStyle(p.dim)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(p.chrome)
        .overlay(alignment: .top) { Rectangle().fill(p.border).frame(height: 1) }
    }
}

// MARK: Branch panel

struct BranchPanel: View {
    @Environment(\.palette) private var p
    @ObservedObject var git: GitModel
    @Binding var isPresented: Bool
    @State private var query = ""
    @State private var pendingDelete: String?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    private var filtered: [GitBranch] {
        let all = git.branches.sorted { ($0.isCurrent ? 0 : 1, $0.name.lowercased()) < ($1.isCurrent ? 0 : 1, $1.name.lowercased()) }
        return trimmed.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    private var canCreate: Bool { !trimmed.isEmpty && !git.branches.contains { $0.name == trimmed } }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search or create branch…", text: $query)
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
                .padding(10)
                .onSubmit {
                    if canCreate { git.createBranch(trimmed); isPresented = false }
                    else if let first = filtered.first, !first.isCurrent { git.switchBranch(first.name); isPresented = false }
                }
            Rectangle().fill(p.border).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if canCreate {
                        Button { git.createBranch(trimmed); isPresented = false } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus").foregroundStyle(p.accent)
                                Text("Create branch “\(trimmed)”").lineLimit(1)
                                Spacer()
                            }
                            .rowStyle(p)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(filtered) { branch in
                        Button {
                            if !branch.isCurrent { git.switchBranch(branch.name) }
                            isPresented = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: branch.isCurrent ? "checkmark" : "arrow.triangle.branch")
                                    .font(.system(size: 11))
                                    .foregroundStyle(branch.isCurrent ? p.accent : p.dim)
                                    .frame(width: 14)
                                Text(branch.name).lineLimit(1)
                                Spacer()
                            }
                            .rowStyle(p)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !branch.isCurrent { Button("Delete Branch…", role: .destructive) { pendingDelete = branch.name } }
                        }
                    }
                    if filtered.isEmpty && !canCreate {
                        Text("No branches").font(.system(size: 12)).foregroundStyle(p.dim).padding(16)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 300)
        .background(p.sidebar)
        .environment(\.palette, p)
        .confirmationDialog(
            "Delete branch “\(pendingDelete ?? "")”?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
            ), titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let name = pendingDelete { git.deleteBranch(name) }
                pendingDelete = nil
            }
        } message: {
            Text("Git refuses to delete a branch that has unmerged commits.")
        }
    }
}

private extension View {
    func rowStyle(_ p: Palette) -> some View {
        self.font(.system(size: 13)).foregroundStyle(p.text)
            .padding(.horizontal, 12).frame(height: 30)
            .contentShape(Rectangle())
    }
}

/// A tri-state checkbox: ticked when everything is staged, a dash when only some of it is.
struct SelectionBox: View {
    @Environment(\.palette) private var p
    let state: GitChangeSelection
    var enabled = true
    var help = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: state == .all ? "checkmark.square.fill" : (state == .partial ? "minus.square.fill" : "square"))
                .font(.system(size: 14))
                .foregroundStyle(state == .none ? p.dim : p.accent)
                .opacity(enabled ? 1 : 0.35)
                .frame(width: 20, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

struct ChangeRow: View {
    @Environment(\.palette) private var p
    let change: GitFileChange
    let staged: Bool
    let selected: Bool
    let open: () -> Void
    let toggleStage: () -> Void
    let discard: () -> Void
    /// Outline depth and whether to show just the file name (the tree already shows the folders).
    var depth = 0
    var compact = false
    @State private var hovering = false

    var body: some View {
        let letter = change.badge(staged: staged)
        HStack(spacing: 6) {
            SelectionBox(
                state: GitChangeSelection.of([change]), enabled: !change.isConflicted,
                help: change.isConflicted ? "Resolve the conflict in a terminal first"
                    : (GitChangeSelection.of([change]) == .all ? "Unstage this file" : "Stage this file"),
                action: toggleStage
            )
            Text(String(letter)).font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(p.gitBadge(letter)).frame(width: 14)
            HStack(spacing: 6) {
                Text(fileName(change.path)).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
                if !compact {
                    Text(directory(change.path)).font(.system(size: 11)).foregroundStyle(p.dim).lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if hovering {
                if (change.hasUnstaged || change.isUntracked) && !change.isConflicted {
                    IconButton(systemName: "arrow.uturn.backward", action: discard).help("Discard changes")
                }
            } else if change.isBinary {
                Text("binary").font(.system(size: 11)).foregroundStyle(p.dim)
            } else if let a = change.additions, let d = change.deletions {
                HStack(spacing: 4) {
                    if a > 0 { Text("+\(a)").foregroundStyle(p.success) }
                    if d > 0 { Text("−\(d)").foregroundStyle(p.danger) }
                }
                .font(.system(size: 11, design: .monospaced))
            }
        }
        .padding(.leading, 8 + CGFloat(depth) * 14).padding(.trailing, 6).frame(height: 28)
        .background(selected ? p.selected : (hovering ? p.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
    }
}

// MARK: Diff view

struct DiffView: View {
    @Environment(\.palette) private var p
    @ObservedObject var git: GitModel
    let workspace: Workspace
    let target: DiffTarget
    @State private var diff: GitDiff?
    @State private var failure: String?
    @State private var pendingRevertFile = false
    /// Set after the view has jumped to the other side of an emptied file, so two empty sides cannot bounce forever.
    @State private var autoSwitched = false

    private var change: GitFileChange? { git.summary?.files.first { $0.path == target.path } }

    private func switchSide(_ staged: Bool) { git.diffTarget = DiffTarget(path: target.path, staged: staged) }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? p.accentForeground : p.dim)
                .padding(.horizontal, 8).frame(height: 20)
                .background(selected ? p.accent : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private func textButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
                .padding(.horizontal, 8).frame(height: 22)
                .background(tint.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    /// Which side of the file is shown: a switch when the file has changes both staged and not, else a label.
    @ViewBuilder private var sideSwitch: some View {
        if let change, change.isStaged, change.hasUnstaged || change.isUntracked || change.isConflicted {
            HStack(spacing: 2) {
                segment("Unstaged", selected: !target.staged) { switchSide(false) }
                segment("Staged", selected: target.staged) { switchSide(true) }
            }
            .padding(2).background(p.selected.opacity(0.6)).clipShape(RoundedRectangle(cornerRadius: 7))
        } else {
            Text(target.staged ? "Staged" : "Unstaged").font(.system(size: 11)).foregroundStyle(p.accent)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(p.accent.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    @ViewBuilder private var fileActions: some View {
        if let change {
            if target.staged {
                textButton("Unstage File", tint: p.dim) { git.unstage(change) }
            } else if !change.isConflicted {
                textButton("Stage File", tint: p.accent) { git.stage(change) }
                // Reverting the file would also drop what is staged, so it is only offered when nothing is.
                if !change.isStaged { textButton("Revert File", tint: p.danger) { pendingRevertFile = true } }
            }
        }
    }

    private struct LoadKey: Hashable { var target: String; var staged: Bool; var generation: Int }

    /// All the comments written so far, in any file, ready to go to the agent as one prompt.
    private var commentBar: some View {
        let files = Set(git.comments.map(\.path)).count
        return HStack(spacing: 10) {
            Image(systemName: "text.bubble").foregroundStyle(p.accent)
            Text("\(git.comments.count) comment\(git.comments.count == 1 ? "" : "s") on \(files) file\(files == 1 ? "" : "s")")
                .font(.system(size: 12)).foregroundStyle(p.text)
            Spacer()
            textButton("Clear", tint: p.dim) { git.clearComments() }
            Button(action: sendToAgent) {
                Text("Send to Agent").font(.system(size: 12, weight: .medium)).foregroundStyle(p.accentForeground)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(p.accent).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Put the comments into the composer as a prompt for the agent in the terminal")
        }
        .padding(.horizontal, 14).frame(height: 38)
        .background(p.chrome)
        .overlay(alignment: .top) { Rectangle().fill(p.border).frame(height: 1) }
    }

    /// The comments go into the composer, not straight into the terminal: you read and edit the prompt first, and the
    /// composer already knows how to send it to the focused pane without the agent mistaking line breaks for Return.
    private func sendToAgent() {
        let prompt = ReviewPrompt.text(for: git.comments)
        guard !prompt.isEmpty else { return }
        let composer = workspace.composer
        composer.draft = composer.draft.isEmpty ? prompt : composer.draft + "\n\n" + prompt
        composer.isOpen = true
        git.clearComments()
        git.diffTarget = nil
    }

    /// After the last hunk of one side is staged or unstaged, show the other side if the file still has changes there,
    /// and close the view when the file has none left.
    private func followRemainingChanges(_ result: GitDiff) {
        if !result.rows.isEmpty { autoSwitched = false; return }
        guard !result.binary, !git.busy, !autoSwitched else { return }
        guard let change else { git.diffTarget = nil; return }
        autoSwitched = true
        if target.staged, change.hasUnstaged || change.isUntracked || change.isConflicted { switchSide(false) }
        else if !target.staged, change.isStaged { switchSide(true) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(fileName(target.path)).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                Text(directory(target.path)).font(.system(size: 11)).foregroundStyle(p.dim)
                sideSwitch
                if let diff {
                    HStack(spacing: 6) {
                        Text("+\(diff.additions)").foregroundStyle(p.success)
                        Text("−\(diff.deletions)").foregroundStyle(p.danger)
                    }
                    .font(.system(size: 11, design: .monospaced))
                }
                Spacer()
                fileActions
                IconButton(systemName: "xmark") { git.diffTarget = nil }
            }
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 36)
            .background(p.chrome)
            .overlay(alignment: .bottom) { Rectangle().fill(p.border).frame(height: 1) }

            ZStack {
                p.background
                if let failure {
                    Text(failure).foregroundStyle(p.dim).font(.system(size: 13)).padding()
                } else if let diff {
                    if diff.binary {
                        Text("Binary file").foregroundStyle(p.dim).font(.system(size: 13))
                    } else if diff.rows.isEmpty {
                        Text(target.staged ? "No staged changes in this file" : "No unstaged changes in this file")
                            .foregroundStyle(p.dim).font(.system(size: 13))
                    } else {
                        DiffRows(
                            diff: diff, staged: target.staged,
                            applyHunk: { action, index in
                                if let patch = diff.patch(forHunk: index) { git.applyHunk(action, patch: patch) }
                            },
                            comments: git.comments.filter { $0.path == target.path },
                            addComment: { row, text in git.addComment(path: target.path, row: row, text: text) },
                            removeComment: { git.removeComment($0) }
                        )
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if !git.comments.isEmpty { commentBar }
        }
        .background(p.background)
        .task(id: LoadKey(target: target.path, staged: target.staged, generation: git.generation)) {
            switch await git.loadDiff(target) {
            case .success(let result):
                diff = result
                failure = nil
                followRemainingChanges(result)
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .confirmationDialog(
            "Discard changes to “\(fileName(target.path))”?", isPresented: $pendingRevertFile, titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) { if let change { git.discard(change) } }
        } message: {
            Text("This cannot be undone. An untracked file is deleted.")
        }
        .onChange(of: target.path) { autoSwitched = false }
        .onExitCommand { git.diffTarget = nil }
    }
}

struct DiffRows: View {
    @Environment(\.palette) private var p
    let diff: GitDiff
    /// Which side is shown; decides the buttons on each hunk.
    var staged = false
    /// Stage, unstage or revert the hunk with this index; nil leaves the hunks without buttons.
    var applyHunk: ((GitModel.HunkAction, Int) -> Void)?
    /// Comments already written for this file, and what to do with a new or removed one; nil turns commenting off.
    var comments: [DiffComment] = []
    var addComment: ((GitDiffRow, String) -> Void)?
    var removeComment: ((UUID) -> Void)?
    @State private var pendingRevert: Int?
    @State private var hovered: Int?
    @State private var composing: Int?
    @State private var draft = ""
    @FocusState private var draftFocused: Bool

    private func hunkButton(_ title: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(tint)
                .padding(.horizontal, 6).frame(height: 15)
                .background(tint.opacity(0.14)).clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func background(_ kind: GitDiffRowKind) -> Color {
        switch kind {
        case .added: return p.success.opacity(0.14)
        case .removed: return p.danger.opacity(0.14)
        case .hunk: return p.info.opacity(0.12)
        default: return .clear
        }
    }

    private func sign(_ kind: GitDiffRowKind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        default: return " "
        }
    }

    /// The line number and side a comment on this row is filed under; nil for rows that cannot be commented on.
    private func commentKey(_ row: GitDiffRow) -> (line: Int, side: DiffComment.Side)? {
        switch row.kind {
        case .added: return row.newLine.map { ($0, .added) }
        case .removed: return row.oldLine.map { ($0, .removed) }
        case .context: return row.newLine.map { ($0, .context) }
        default: return nil
        }
    }

    private func comments(for row: GitDiffRow) -> [DiffComment] {
        guard let key = commentKey(row) else { return [] }
        return comments.filter { $0.line == key.line && $0.side == key.side }
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.rows) { row in
                    VStack(alignment: .leading, spacing: 0) {
                        line(row)
                        ForEach(comments(for: row)) { commentView($0) }
                        if composing == row.id { editor(for: row) }
                    }
                }
                if diff.truncated {
                    Text("Diff truncated — the file is too large to show in full")
                        .font(.system(size: 12)).foregroundStyle(p.dim).padding(12)
                }
            }
            .textSelection(.enabled)
        }
        .confirmationDialog(
            "Discard this hunk?", isPresented: Binding(get: { pendingRevert != nil }, set: { if !$0 { pendingRevert = nil } }),
            titleVisibility: .visible
        ) {
            Button("Discard Hunk", role: .destructive) {
                if let index = pendingRevert { applyHunk?(.revert, index) }
                pendingRevert = nil
            }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func line(_ row: GitDiffRow) -> some View {
        HStack(spacing: 0) {
            if row.kind == .hunk {
                Text(row.text).foregroundStyle(p.info)
                    .padding(.leading, 12)
                if let applyHunk, let index = row.hunk, diff.supportsHunkActions {
                    HStack(spacing: 6) {
                        if staged {
                            hunkButton("Unstage Hunk", tint: p.dim, help: "Remove only this hunk from the staged changes") {
                                applyHunk(.unstage, index)
                            }
                        } else {
                            hunkButton("Stage Hunk", tint: p.accent, help: "Stage only this hunk") { applyHunk(.stage, index) }
                            hunkButton("Revert", tint: p.danger, help: "Discard this hunk from the file") { pendingRevert = index }
                        }
                    }
                    .padding(.leading, 14)
                }
            } else {
                Text(row.oldLine.map(String.init) ?? "").frame(width: 44, alignment: .trailing)
                Text(row.newLine.map(String.init) ?? "").frame(width: 44, alignment: .trailing)
                Text(sign(row.kind)).frame(width: 22)
                    .foregroundStyle(row.kind == .added ? p.success : p.danger)
                Text(row.text.isEmpty ? " " : row.text)
                    .foregroundStyle(row.kind == .note ? p.dim : p.text)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(p.dim)
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .frame(height: 19)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(background(row.kind))
        .overlay(alignment: .leading) {
            if addComment != nil, hovered == row.id, commentKey(row) != nil, composing != row.id {
                Button { composing = row.id; draft = "" } label: {
                    Image(systemName: "plus.square.fill").font(.system(size: 13)).foregroundStyle(p.accent)
                        .frame(width: 22, height: 19).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Comment on this line")
            }
        }
        .onHover { inside in
            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
    }

    private func commentView(_ comment: DiffComment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(p.accent).padding(.top, 1)
            Text(comment.text).font(.system(size: 12)).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { removeComment?(comment.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.dim)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove comment")
        }
        .padding(8)
        .frame(width: 520, alignment: .leading)
        .background(p.accent.opacity(0.12))
        .overlay(alignment: .leading) { Rectangle().fill(p.accent).frame(width: 2) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(.leading, 98).padding(.vertical, 3)
    }

    private func editor(for row: GitDiffRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Comment for the agent…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(p.text)
                .lineLimit(1...6)
                .focused($draftFocused)
                .padding(8)
                .background(p.selected.opacity(0.8)).clipShape(RoundedRectangle(cornerRadius: 6))
                .onKeyPress(.escape) { composing = nil; return .handled }
            HStack(spacing: 8) {
                hunkButton("Cancel", tint: p.dim, help: "Esc") { composing = nil }
                hunkButton("Add Comment", tint: p.accent, help: "⌘↩") { submit(row) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 520, alignment: .leading)
        .padding(.leading, 98).padding(.vertical, 6)
        .onAppear { draftFocused = true }
    }

    private func submit(_ row: GitDiffRow) {
        addComment?(row, draft)
        composing = nil
        draft = ""
    }
}
