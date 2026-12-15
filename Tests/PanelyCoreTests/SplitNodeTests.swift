import XCTest
@testable import PanelyCore

final class SplitNodeTests: XCTestCase {
    func testSplitAndRemove() {
        let a = UUID(), b = UUID(), c = UUID()
        var root = SplitNode.leaf(a)
        XCTAssertTrue(root.split(a, axis: .horizontal, newID: b))
        XCTAssertTrue(root.split(b, axis: .vertical, newID: c))
        XCTAssertEqual(root.leafIDs, [a, b, c])
        XCTAssertEqual(root.removing(b)?.leafIDs, [a, c])
        XCTAssertNil(SplitNode.leaf(a).removing(a))
        XCTAssertFalse(root.split(UUID(), axis: .horizontal, newID: UUID()))
    }

    func testReplacingKeepsPositionAndAxes() {
        let a = UUID(), b = UUID(), c = UUID(), n = UUID()
        var root = SplitNode.leaf(a)
        root.split(a, axis: .horizontal, newID: b)
        root.split(b, axis: .vertical, newID: c)
        let swapped = root.replacing(b, with: n)
        XCTAssertEqual(swapped.leafIDs, [a, n, c])
        XCTAssertEqual(root.removing(b), swapped.removing(n))
        XCTAssertEqual(root.replacing(UUID(), with: n), root) // an unknown id changes nothing
        XCTAssertEqual(SplitNode.leaf(a).replacing(a, with: n), .leaf(n))
    }
}
