import Foundation

/// When a terminal that is out of sight can give its view back to the system. The shell keeps running on the terminal
/// server either way; the next time the tab is shown a new view replays the server's saved output.
public enum IdleTerminalPolicy {
    public static let releaseAfter: TimeInterval = 15 * 60

    /// Only a terminal that has been hidden for a while and has nothing going on is released: a running program
    /// (even an agent waiting for input), fresh output or an unseen notification keeps its view.
    public static func shouldRelease(
        hiddenFor: TimeInterval, hasForegroundProgram: Bool, isStreaming: Bool, needsAttention: Bool,
        after threshold: TimeInterval = releaseAfter
    ) -> Bool {
        hiddenFor >= threshold && !hasForegroundProgram && !isStreaming && !needsAttention
    }
}
