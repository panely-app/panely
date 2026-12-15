import XCTest
@testable import PanelyCore

final class TabFilterTests: XCTestCase {
    func testAllMatchesEverything() {
        XCTAssertTrue(TabFilter.all.matches(agent: nil, working: false))
        XCTAssertTrue(TabFilter.all.matches(agent: .claude, working: true))
    }

    func testWorkingNeedsOutputNotAnAgent() {
        XCTAssertTrue(TabFilter.working.matches(agent: nil, working: true))
        XCTAssertFalse(TabFilter.working.matches(agent: .claude, working: false))
    }

    func testAgentFiltersMatchOnlyThatAgentWhetherOrNotItIsWorking() {
        XCTAssertTrue(TabFilter.claude.matches(agent: .claude, working: false))
        XCTAssertFalse(TabFilter.claude.matches(agent: .codex, working: true))
        XCTAssertTrue(TabFilter.codex.matches(agent: .codex, working: true))
        XCTAssertFalse(TabFilter.codex.matches(agent: nil, working: true))
    }

    func testRawValuesAreStableForSavedChoices() {
        XCTAssertEqual(TabFilter.allCases.map(\.rawValue), ["all", "working", "claude", "codex"])
        XCTAssertEqual(TabFilter(rawValue: "nonsense") ?? .all, .all)
    }
}
