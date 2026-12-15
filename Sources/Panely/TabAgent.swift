import Darwin
import PanelyCore
import SwiftUI

/// Which tabs have Claude Code or Codex running in them, found by walking each tab's shell processes.
/// Probing is throttled and runs off the main thread; the published state only changes when the answer does.
@MainActor
final class TabAgentModel: ObservableObject {
    @Published private(set) var kinds: [UUID: AgentKind] = [:]
    /// Called after `kinds` changed, so the owner can refresh views that read it without observing this object.
    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "panely.tab-agents", qos: .utility)
    private var probing = false
    private var lastProbe = Date.distantPast

    /// `shells` lists, for every terminal tab, the shell process of each of its panes (the focused pane first).
    func update(shells: [(tab: UUID, pids: [pid_t])]) {
        guard !probing, Date().timeIntervalSince(lastProbe) >= 3 else { return }
        probing = true
        lastProbe = Date()
        queue.async { [weak self] in
            var found: [UUID: AgentKind] = [:]
            for (tab, pids) in shells {
                for pid in pids {
                    if let agent = AgentProbe.find(under: pid) { found[tab] = agent.kind; break }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.probing = false
                    if self.kinds != found {
                        self.kinds = found
                        self.onChange?()
                    }
                }
            }
        }
    }
}

/// A small stylized mark for each agent. These are drawn here, not the companies' official logos.
struct AgentMark: View {
    let kind: AgentKind
    let size: CGFloat

    var body: some View {
        switch kind {
        case .claude:
            // Claude's orange spark: twelve rays from one point.
            ZStack {
                ForEach(0..<6, id: \.self) { index in
                    Capsule().frame(width: size * 0.15, height: size)
                        .rotationEffect(.degrees(Double(index) * 30))
                }
            }
            .foregroundStyle(Color(red: 0.851, green: 0.467, blue: 0.341))
            .frame(width: size, height: size)
        case .codex:
            // Codex: a terminal prompt on a blue rounded square.
            RoundedRectangle(cornerRadius: size * 0.3)
                .fill(LinearGradient(
                    colors: [Color(red: 0.55, green: 0.5, blue: 1.0), Color(red: 0.25, green: 0.4, blue: 0.95)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(
                    Text(">_").font(.system(size: size * 0.52, weight: .heavy, design: .monospaced)).foregroundStyle(.white)
                        .offset(y: -size * 0.02)
                )
                .frame(width: size, height: size)
        }
    }
}

/// The icon of a tab: a pin, a document, the agent running in it, or a plain terminal.
struct TabGlyph: View {
    let tab: Tab
    let agent: AgentKind?
    let accent: Color
    let size: CGFloat

    var body: some View {
        if tab.isPinned {
            Image(systemName: "pin.fill").font(.system(size: size)).foregroundStyle(accent)
        } else if tab.editorPath != nil {
            Image(systemName: "doc.text").font(.system(size: size)).foregroundStyle(accent)
        } else if let agent {
            AgentMark(kind: agent, size: size + 1)
        } else {
            Image(systemName: "terminal").font(.system(size: size)).foregroundStyle(accent)
        }
    }
}
