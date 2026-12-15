import Foundation

public enum SplitAxis: Equatable, Sendable, Codable {
    /// Panes side by side.
    case horizontal
    /// Panes stacked.
    case vertical
}

public indirect enum SplitNode: Equatable, Sendable, Codable {
    case leaf(UUID)
    case split(axis: SplitAxis, first: SplitNode, second: SplitNode)

    public var leafIDs: [UUID] {
        switch self {
        case .leaf(let id): return [id]
        case .split(_, let a, let b): return a.leafIDs + b.leafIDs
        }
    }

    /// Splits the leaf `id`, placing `newID` after it. Returns false if `id` is not found.
    @discardableResult
    public mutating func split(_ id: UUID, axis: SplitAxis, newID: UUID) -> Bool {
        switch self {
        case .leaf(let leafID):
            guard leafID == id else { return false }
            self = .split(axis: axis, first: .leaf(id), second: .leaf(newID))
            return true
        case .split(let ax, var a, var b):
            if a.split(id, axis: axis, newID: newID) {
                self = .split(axis: ax, first: a, second: b)
                return true
            }
            if b.split(id, axis: axis, newID: newID) {
                self = .split(axis: ax, first: a, second: b)
                return true
            }
            return false
        }
    }

    /// Returns the tree with leaf `id` swapped for `newID`, in the same place and with the same neighbours.
    public func replacing(_ id: UUID, with newID: UUID) -> SplitNode {
        switch self {
        case .leaf(let leaf): return leaf == id ? .leaf(newID) : self
        case .split(let axis, let a, let b):
            return .split(axis: axis, first: a.replacing(id, with: newID), second: b.replacing(id, with: newID))
        }
    }

    /// Returns the tree without leaf `id`, or nil if nothing remains.
    public func removing(_ id: UUID) -> SplitNode? {
        switch self {
        case .leaf(let leafID):
            return leafID == id ? nil : self
        case .split(let ax, let a, let b):
            let na = a.removing(id), nb = b.removing(id)
            switch (na, nb) {
            case (nil, nil): return nil
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (let x?, let y?): return .split(axis: ax, first: x, second: y)
            }
        }
    }
}
