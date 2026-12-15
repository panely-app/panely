import PanelyCore
import SwiftUI

/// Subagents that Claude Code is running or just finished, read from its session files (see `SubagentWatcher`).
/// Polling is throttled and runs off the main thread; the published state only changes when something did.
@MainActor
final class SubagentModel: ObservableObject {
    /// Running agents plus the ones that finished in the last ten minutes, running first.
    @Published private(set) var runs: [SubagentRun] = []
    @Published private(set) var runningIDs: Set<String> = []

    private let watcher = SubagentWatcher()
    private let queue = DispatchQueue(label: "panely.subagents", qos: .utility)
    private var polling = false
    private var lastPoll = Date.distantPast

    var runningCount: Int { runningIDs.count }
    func isRunning(_ run: SubagentRun) -> Bool { runningIDs.contains(run.id) }

    /// Called from the app's regular tick; does nothing if polled less than two seconds ago.
    func refresh() {
        guard !polling, Date().timeIntervalSince(lastPoll) >= 2 else { return }
        polling = true
        lastPoll = Date()
        let watcher = watcher
        let keepFinished: TimeInterval = 10 * 60
        queue.async { [weak self] in
            let now = Date()
            let shown = watcher.poll(now: now).filter { $0.isRunning(at: now) || now.timeIntervalSince($0.lastActivity) < keepFinished }
            let running = Set(shown.filter { $0.isRunning(at: now) }.map(\.id))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.polling = false
                    if self.runs != shown { self.runs = shown }
                    if self.runningIDs != running { self.runningIDs = running }
                }
            }
        }
    }

    private func candidates(_ projects: [Project]) -> [SubagentMatcher.Candidate<UUID>] {
        // An agent's folder is on this Mac, so a project on a server can never own one.
        projects.filter { !$0.isRemote }.map { SubagentMatcher.Candidate(id: $0.id, path: $0.path, exactOnly: $0.isHome) }
    }

    /// Running agents whose session was started inside this project.
    func running(in project: UUID, projects: [Project]) -> [SubagentRun] {
        let all = candidates(projects)
        return runs.filter { runningIDs.contains($0.id) && SubagentMatcher.project(for: $0.cwd, among: all) == project }
    }

    func projectName(of run: SubagentRun, projects: [Project]) -> String {
        if let id = SubagentMatcher.project(for: run.cwd, among: candidates(projects)),
           let project = projects.first(where: { $0.id == id }) { return project.name }
        return run.cwd.map { ($0 as NSString).lastPathComponent } ?? "unknown folder"
    }
}

/// Spinner and count shown next to a project or tab that has agents running.
struct AgentBadge: View {
    @Environment(\.palette) private var p
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
            Text("\(count)").font(.system(size: 10, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(p.accent)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(p.accent.opacity(0.15)).clipShape(Capsule())
        .help(count == 1 ? "1 agent running" : "\(count) agents running")
    }
}

/// Status bar entry that opens the agent list.
struct AgentsChip: View {
    @Environment(\.palette) private var p
    @ObservedObject var model: SubagentModel
    @ObservedObject var workspace: Workspace
    @State private var showList = false

    var body: some View {
        if !model.runs.isEmpty {
            Button { showList.toggle() } label: {
                HStack(spacing: 5) {
                    if model.runningCount > 0 {
                        ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
                    } else {
                        Image(systemName: "checkmark.circle")
                    }
                    Text(model.runningCount > 0 ? (model.runningCount == 1 ? "1 agent" : "\(model.runningCount) agents") : "Agents")
                }
                .foregroundStyle(model.runningCount > 0 ? p.accent : p.dim)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showList, arrowEdge: .top) {
                SubagentList(model: model, workspace: workspace)
            }
        }
    }
}

struct SubagentList: View {
    @Environment(\.palette) private var p
    @ObservedObject var model: SubagentModel
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agents").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                Spacer()
                Text("\(model.runningCount) running").font(.system(size: 11)).foregroundStyle(p.dim)
            }
            .padding(.horizontal, 14).frame(height: 38)
            Rectangle().fill(p.border).frame(height: 1)
            if model.runs.isEmpty {
                Text("No agents running").font(.system(size: 13)).foregroundStyle(p.dim).padding(24)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.runs) { run in
                                SubagentRow(
                                    run: run, running: model.isRunning(run), now: context.date,
                                    project: model.projectName(of: run, projects: workspace.projects)
                                )
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 400)
        .background(p.sidebar)
        .environment(\.palette, p)
    }
}

private struct SubagentRow: View {
    @Environment(\.palette) private var p
    let run: SubagentRun
    let running: Bool
    let now: Date
    let project: String

    private var elapsed: TimeInterval { max(0, (running ? now : run.lastActivity).timeIntervalSince(run.startedAt)) }
    private var model: String? { run.model.map { $0.hasPrefix("claude-") ? String($0.dropFirst(7)) : $0 } }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if running {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(p.success)
                }
            }
            .frame(width: 16, height: 16).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(run.type).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                    Text(run.summary).font(.system(size: 12)).foregroundStyle(p.dim).lineLimit(1)
                }
                if running, let tool = run.currentTool {
                    Text(tool).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.accent).lineLimit(1)
                }
                Text(details).font(.system(size: 11)).foregroundStyle(p.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(run.summary)
    }

    private var details: String {
        var parts = [project]
        if let model { parts.append(model) }
        parts.append(running ? duration(elapsed) : "took \(duration(elapsed))")
        parts.append("\(tokens(run.outputTokens)) out · \(tokens(run.contextTokens)) ctx")
        if run.isBackground { parts.append("background") }
        return parts.joined(separator: " · ")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : (s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s")
    }

    private func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : (n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)")
    }
}
