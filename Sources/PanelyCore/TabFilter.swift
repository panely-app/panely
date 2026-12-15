import Foundation

/// Which terminal tabs the sidebar lists: everything, only those with a program producing output, or only those
/// running a given coding agent.
public enum TabFilter: String, CaseIterable, Sendable {
    case all, working, claude, codex

    public var title: String {
        switch self {
        case .all: return "All"
        case .working: return "Working"
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }

    public func matches(agent: AgentKind?, working: Bool) -> Bool {
        switch self {
        case .all: return true
        case .working: return working
        case .claude: return agent == .claude
        case .codex: return agent == .codex
        }
    }
}
