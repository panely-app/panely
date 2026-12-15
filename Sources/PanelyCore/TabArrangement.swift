import Foundation

public struct TabInfo: Equatable, Sendable {
    public var id: UUID
    public var isPinned: Bool
    public init(id: UUID, isPinned: Bool = false) { self.id = id; self.isPinned = isPinned }
}

public enum TabCloseScope: Sendable {
    case others, left, right
}

public enum TabSide: Sendable {
    case left, right
}

/// Pure rules for pinned tabs, which always stay together at the left of the tab bar.
public enum TabArrangement {
    /// Tabs that "Close Other Tabs / to the Left / to the Right" would close. Pinned tabs are kept.
    public static func closable(in tabs: [TabInfo], anchor: UUID, scope: TabCloseScope) -> [UUID] {
        guard let anchorIndex = tabs.firstIndex(where: { $0.id == anchor }) else { return [] }
        return tabs.enumerated().filter { index, tab in
            guard tab.id != anchor, !tab.isPinned else { return false }
            switch scope {
            case .others: return true
            case .left: return index < anchorIndex
            case .right: return index > anchorIndex
            }
        }.map(\.element.id)
    }

    /// Where a new (unpinned) tab goes when added beside `anchor`; never inside the pinned group.
    public static func insertionIndex(in tabs: [TabInfo], beside anchor: UUID, side: TabSide) -> Int {
        let pinned = tabs.prefix { $0.isPinned }.count
        guard let anchorIndex = tabs.firstIndex(where: { $0.id == anchor }) else { return tabs.count }
        return max(pinned, side == .left ? anchorIndex : anchorIndex + 1)
    }

    /// Stable partition: pinned tabs first, everything else keeps its order.
    public static func normalized<T>(_ tabs: [T], isPinned: (T) -> Bool) -> [T] {
        tabs.filter(isPinned) + tabs.filter { !isPinned($0) }
    }
}
