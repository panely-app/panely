import PanelyCore
import SwiftUI

/// Right-hand Source Control panel: branch picker, Branch (commit + changes outline) and History tabs.
struct SourceControlPanel: View {
    enum Tab: String, CaseIterable {
        case branch = "Branch", history = "History", deploy = "Deploy"
        var icon: String {
            switch self {
            case .branch: return "arrow.triangle.branch"
            case .history: return "clock.arrow.circlepath"
            case .deploy: return "shippingbox"
            }
        }
    }

    @Environment(\.palette) private var p
    @ObservedObject var git: GitModel
    @ObservedObject var workspace: Workspace
    @AppStorage("commitAction") private var commitAction = "commit"
    @AppStorage("sourceControlTab") private var tabRaw = Tab.branch.rawValue
    @State private var message = ""
    @State private var collapsed: Set<String> = []
    @State private var showBranches = false
    @State private var confirmDiscardAll = false
    @State private var pendingDiscard: GitFileChange?

    /// Deploy is for server projects only.
    private var tabs: [Tab] { Tab.allCases.filter { $0 != .deploy || workspace.currentProject.isRemote } }
    private var tab: Tab { tabs.contains(where: { $0.rawValue == tabRaw }) ? Tab(rawValue: tabRaw) ?? .branch : .branch }
    /// Where a push of this branch will go.
    private var pushTarget: GitRemote? { GitRemote.pushTarget(upstream: git.summary?.upstream, among: git.remotes) }
    private var staged: [GitFileChange] { git.summary?.staged ?? [] }
    private var unstaged: [GitFileChange] { git.summary?.unstaged ?? [] }
    private var canCommit: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !staged.isEmpty && !git.busy
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            if git.info == nil {
                empty(git.unavailable ?? "Not a Git repository")
                if workspace.currentProject.isRemote {
                    // Deploy commands do not need Git, so a server folder without a repository still gets them.
                    divider
                    DeployTab(workspace: workspace)
                } else {
                    Spacer(minLength: 0)
                }
            } else {
                branchSelector
                remoteLine
                tabBar
                switch tab {
                case .branch: branchTab
                case .history: historyTab
                case .deploy: DeployTab(workspace: workspace)
                }
            }
        }
        .background(p.sidebar)
        .confirmationDialog("Discard all unstaged changes?", isPresented: $confirmDiscardAll, titleVisibility: .visible) {
            Button("Discard \(unstaged.count) Files", role: .destructive) { git.discardAllUnstaged() }
        } message: {
            Text("This cannot be undone. Untracked files are deleted, and a file that is partly staged loses its staged changes too.")
        }
        .confirmationDialog(
            "Discard changes to “\(pendingDiscard.map { ($0.path as NSString).lastPathComponent } ?? "")”?",
            isPresented: Binding(get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }),
            titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) {
                if let change = pendingDiscard { git.discard(change) }
                pendingDiscard = nil
            }
        } message: {
            Text(pendingDiscard?.isStaged == true
                 ? "This also drops what is staged for this file. This cannot be undone." : "This cannot be undone.")
        }
    }

    private var divider: some View { Rectangle().fill(p.border).frame(height: 1) }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(p.dim)
                .padding(.trailing, 6)
            Text("Source Control").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
            if let host = git.info?.host {
                Text(host).font(.system(size: 11)).foregroundStyle(p.faint).lineLimit(1).padding(.leading, 6)
            }
            Spacer()
            if git.busy { ProgressView().controlSize(.small).scaleEffect(0.7) }
            IconButton(systemName: "arrow.clockwise") { git.reload() }.help(git.info?.host == nil ? "Refresh" : "Fetch and refresh")
            IconButton(systemName: "xmark") { git.showChanges = false }.help("Close")
        }
        .padding(.leading, 14).padding(.trailing, 6).frame(height: 38)
    }

    private var branchSelector: some View {
        Button { showBranches.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 13)).foregroundStyle(p.dim)
                Text(git.summary?.branch ?? "detached").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(p.text).lineLimit(1)
                if let s = git.summary, s.ahead > 0 || s.behind > 0 {
                    Text([s.ahead > 0 ? "↑\(s.ahead)" : nil, s.behind > 0 ? "↓\(s.behind)" : nil].compactMap { $0 }.joined(separator: " "))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.accent)
                }
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 11)).foregroundStyle(p.dim)
            }
            .padding(.horizontal, 14).frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showBranches, arrowEdge: .bottom) {
            BranchPanel(git: git, isPresented: $showBranches)
        }
    }

    /// The remote a push goes to, with its address (any login in it removed).
    private var remoteLine: some View {
        HStack(spacing: 6) {
            if let target = pushTarget {
                Image(systemName: "link").font(.system(size: 10)).foregroundStyle(p.dim)
                Text(target.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(p.dim)
                Text(target.displayURL).font(.system(size: 11)).foregroundStyle(p.faint)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(p.dim)
                Text(git.remotes.isEmpty ? "No remote configured" : "Branch has no upstream and there is no origin")
                    .font(.system(size: 11)).foregroundStyle(p.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
        .help(pushTarget.map { "Pushes go to \($0.name): \($0.displayURL)" } ?? "Add one with: git remote add origin <url>")
        .contextMenu {
            if let target = pushTarget {
                Button("Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(target.displayURL, forType: .string)
                }
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { item in
                let selected = item == tab
                Button { tabRaw = item.rawValue } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon).font(.system(size: 12))
                        Text(item.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular))
                        if item == .branch, let count = git.summary?.changeCount, count > 0 {
                            Text("\(count)").font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(p.hover).clipShape(Capsule())
                        }
                    }
                    .foregroundStyle(selected ? p.text : p.dim)
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(selected ? p.accent : .clear).frame(height: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .overlay(alignment: .bottom) { divider }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(p.dim)
            .frame(maxWidth: .infinity).padding(.top, 40)
    }

    // MARK: Branch tab

    private var allFiles: [GitFileChange] { git.summary?.files ?? [] }

    private var branchTab: some View {
        VStack(spacing: 0) {
            commitBox
            divider
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if allFiles.isEmpty { empty("Working tree clean") } else { changesList }
                }
            }
        }
    }

    /// One list of every changed file as a folder outline; the checkbox of a file, a folder or the whole list says
    /// how much of it is staged, and clicking it stages or unstages that much. A commit takes what is ticked.
    private var changesList: some View {
        let key = "c:section"
        let open = !collapsed.contains(key)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                SelectionBox(
                    state: GitChangeSelection.of(allFiles.filter { !$0.isConflicted }),
                    help: "Stage or unstage everything"
                ) { git.toggleStaged(allFiles) }
                Button { toggle(key) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                            .frame(width: 12)
                        Text("Changes").font(.system(size: 12, weight: .semibold))
                        Text("\(allFiles.count)").font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(p.hover).clipShape(Capsule())
                        if !staged.isEmpty {
                            Text("\(staged.count) staged").font(.system(size: 11)).foregroundStyle(p.accent)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(p.dim)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !unstaged.isEmpty {
                    sectionButton("arrow.uturn.backward", help: "Discard all unstaged changes") { confirmDiscardAll = true }
                }
            }
            .padding(.leading, 8).padding(.trailing, 6).frame(height: 32)
            if open {
                ForEach(GitChangeTree.rows(for: allFiles, prefix: "c:", collapsed: collapsed)) { row in
                    switch row.kind {
                    case .folder(let expanded): folderRow(row, expanded: expanded)
                    case .file(let change): fileRow(change, depth: row.depth)
                    }
                }
            }
        }
    }

    private var commitBox: some View {
        let summary = git.summary
        // A branch that tracks nothing is published to origin, so without one there is nowhere to push.
        let canPush = !git.busy && ((summary?.ahead ?? 0) > 0 || (summary?.upstream == nil && (summary?.hasCommits ?? false) && pushTarget != nil))
        let canPull = !git.busy && summary?.upstream != nil && summary?.upstreamGone != true
        let pushAfter = commitAction == "commitAndPush" && pushTarget != nil
        let count = staged.count
        let title = (count > 0 ? "Commit \(count) file\(count == 1 ? "" : "s")" : "Commit") + (pushAfter ? " & Push" : "")
        return VStack(spacing: 8) {
            TextField("Commit message (⌘↩ to commit)", text: $message, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
                .lineLimit(2...6)
                .padding(10)
                .background(p.background.opacity(0.7)).clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 6) {
                HStack(spacing: 1) {
                    Button { runCommit(push: pushAfter) } label: {
                        Label(title, systemImage: "checkmark")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(p.accentForeground)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(canCommit ? p.accent : p.accent.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCommit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(count == 0 ? "Tick the files to commit" : (pushAfter ? "Commit the ticked files, then push" : "Commit the ticked files"))
                    Menu {
                        Button("Commit") { commitAction = "commit"; runCommit(push: false) }
                        Button("Commit & Push") { commitAction = "commitAndPush"; runCommit(push: true) }
                            .disabled(pushTarget == nil)
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(p.accentForeground)
                            .frame(width: 26, height: 30)
                            .background(canCommit ? p.accent : p.accent.opacity(0.35))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(!canCommit)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                syncButton("arrow.down", enabled: canPull, highlight: (summary?.behind ?? 0) > 0,
                           help: (summary?.behind ?? 0) > 0 ? "Pull \(summary?.behind ?? 0) commits (fast-forward)" : "Pull (fast-forward)") {
                    git.pull()
                }
                syncButton("arrow.up", enabled: canPush, highlight: (summary?.ahead ?? 0) > 0,
                           help: summary?.upstream == nil
                               ? "Publish branch to \(pushTarget?.name ?? "origin")"
                               : "Push \(summary?.ahead ?? 0) commits to \(pushTarget?.name ?? "the remote")") {
                    git.push()
                }
            }
            if count == 0 && !allFiles.isEmpty {
                Text("Tick the files to include in the commit.").font(.system(size: 11)).foregroundStyle(p.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
    }

    private func runCommit(push: Bool) {
        let text = message
        if push {
            git.commitAndPush(message: text) { message = "" }
        } else {
            git.commit(message: text, includeUnstaged: false) { message = "" }
        }
    }

    private func syncButton(
        _ icon: String, enabled: Bool, highlight: Bool, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(highlight && enabled ? p.accent : p.dim.opacity(enabled ? 1 : 0.4))
                .frame(width: 30, height: 30)
                .background(p.background.opacity(0.7)).clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }

    private func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
    }

    private func sectionButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        IconButton(systemName: icon, action: action).help(help)
    }

    private func folderRow(_ row: GitChangeTreeRow, expanded: Bool) -> some View {
        HStack(spacing: 6) {
            SelectionBox(
                state: GitChangeSelection.of(row.files.filter { !$0.isConflicted }),
                enabled: row.files.contains { !$0.isConflicted },
                help: "Stage or unstage everything in this folder"
            ) { git.toggleStaged(row.files) }
            Button { toggle(row.id) } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(p.dim).frame(width: 12)
                    Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(p.dim)
                    Text(row.name).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 8 + CGFloat(row.depth) * 14).padding(.trailing, 6).frame(height: 26)
    }

    private func fileRow(_ change: GitFileChange, depth: Int) -> some View {
        // Fully staged files show their staged letter; a file with more edits on top shows the work-tree letter.
        let fullyStaged = GitChangeSelection.of([change]) == .all
        // The diff opens on the side that has something to review: unstaged first.
        let showStaged = change.isStaged && !(change.hasUnstaged || change.isUntracked || change.isConflicted)
        return ChangeRow(
            change: change, staged: fullyStaged,
            selected: git.diffTarget?.path == change.path,
            open: { git.diffTarget = DiffTarget(path: change.path, staged: showStaged) },
            toggleStage: { git.toggleStaged([change]) },
            discard: { pendingDiscard = change },
            depth: depth + 1, compact: true
        )
    }

    // MARK: History tab

    private var historyTab: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if git.commits.isEmpty {
                    empty("No commits yet")
                } else {
                    ForEach(git.commits) { commit in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(commit.subject).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(commit.shortHash).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.accent)
                                Text("\(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                                    .font(.system(size: 11)).foregroundStyle(p.dim).lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(commit.subject)
                    }
                }
            }
        }
    }
}
