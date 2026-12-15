import XCTest
@testable import PanelyCore

final class IdleTerminalPolicyTests: XCTestCase {
    private func release(hidden: TimeInterval, program: Bool = false, streaming: Bool = false, attention: Bool = false) -> Bool {
        IdleTerminalPolicy.shouldRelease(hiddenFor: hidden, hasForegroundProgram: program, isStreaming: streaming, needsAttention: attention)
    }

    func testAnIdleShellIsReleasedOnlyAfterTheThreshold() {
        XCTAssertFalse(release(hidden: 14 * 60 + 59))
        XCTAssertTrue(release(hidden: 15 * 60))
        XCTAssertTrue(release(hidden: 3 * 3600))
    }

    func testARunningProgramKeepsItsView() {
        XCTAssertFalse(release(hidden: 3600, program: true))
    }

    func testOutputOrAnUnseenNotificationKeepsTheView() {
        XCTAssertFalse(release(hidden: 3600, streaming: true))
        XCTAssertFalse(release(hidden: 3600, attention: true))
    }
}
