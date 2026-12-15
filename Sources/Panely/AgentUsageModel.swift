import PanelyCore
import SwiftUI

/// What the sidebar shows: the agent in the focused terminal and its remaining limits.
@MainActor
final class AgentUsageModel: ObservableObject {
    @Published private(set) var agent: AgentKind?
    @Published private(set) var usage: AgentUsage?

    private var fetching = false
    private var lastFetch = Date.distantPast
    private var executable: URL?

    private static let refreshInterval: [AgentKind: TimeInterval] = [.codex: 15, .claude: 90]

    /// Called regularly with the focused pane's shell; cheap when nothing changed.
    func update(shellPid: pid_t?) {
        guard let shellPid, shellPid > 0, let found = AgentProbe.find(under: shellPid) else {
            if agent != nil { agent = nil; usage = nil }
            return
        }
        if agent != found.kind {
            agent = found.kind
            usage = nil
            lastFetch = .distantPast
        }
        executable = found.executable
        guard !fetching, Date().timeIntervalSince(lastFetch) >= (Self.refreshInterval[found.kind] ?? 60) else { return }
        fetching = true
        lastFetch = Date()
        let kind = found.kind, program = Self.claudeProgram(running: found.executable)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: AgentUsage?
            switch kind {
            case .codex: result = CodexUsageReader.latest()
            case .claude: result = program.flatMap { ClaudeUsageClient.fetch(executable: $0) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fetching = false
                    if self.agent == kind { self.usage = result ?? self.usage }
                }
            }
        }
    }

    /// The running `claude` itself when it is the native program; otherwise a likely install location.
    private static func claudeProgram(running: URL) -> URL? {
        let manager = FileManager.default
        if (running.lastPathComponent == "claude" || running.path.contains("/claude/versions/")),
           manager.isExecutableFile(atPath: running.path) { return running }
        let home = manager.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { manager.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}

struct AgentUsageCard: View {
    @Environment(\.palette) private var p
    let agent: AgentKind
    let usage: AgentUsage?

    private func barColor(remaining: Double) -> Color {
        remaining < 10 ? p.danger : remaining < 25 ? p.warning : p.accent
    }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle").font(.system(size: 11))
                Text(agent.displayName).font(.system(size: 12, weight: .medium))
                Spacer()
                if let plan = usage?.plan { Text(plan.capitalized).font(.system(size: 11)).foregroundStyle(p.faint) }
            }
            .foregroundStyle(p.text)
            if let usage {
                ForEach(usage.windows, id: \.label) { window in
                    let remaining = window.remaining(at: now)
                    VStack(spacing: 3) {
                        HStack {
                            Text(window.label).foregroundStyle(p.dim)
                            Spacer()
                            Text("\(Int(remaining.rounded()))% left").foregroundStyle(p.text)
                        }
                        .font(.system(size: 11).monospacedDigit())
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(p.border)
                                Capsule().fill(barColor(remaining: remaining))
                                    .frame(width: geo.size.width * remaining / 100)
                            }
                        }
                        .frame(height: 4)
                    }
                    .help(window.resetText(at: now).map { "\(window.label) limit resets in \($0)" } ?? "\(window.label) limit")
                }
            } else {
                Text("Reading limits…").font(.system(size: 11)).foregroundStyle(p.faint)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.selected)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }
}

/// Shows the card only while an agent runs in the focused terminal.
struct AgentUsageSlot: View {
    @ObservedObject var model: AgentUsageModel

    var body: some View {
        if let agent = model.agent { AgentUsageCard(agent: agent, usage: model.usage) }
    }
}
