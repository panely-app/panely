import XCTest
@testable import PanelyCore

final class FuzzyMatchTests: XCTestCase {
    func testSubsequenceMatchesAndMissesAreNil() {
        XCTAssertNotNil(FuzzyMatch.score("nt", in: "New Tab"))
        XCTAssertNil(FuzzyMatch.score("xyz", in: "New Tab"))
        XCTAssertNil(FuzzyMatch.score("bt", in: "Tab New"), "characters must appear in order")
        XCTAssertEqual(FuzzyMatch.score("", in: "anything"), 0)
    }

    func testPrefixAndWordStartRankHigher() {
        let ranked = FuzzyMatch.rank(["Split Right", "Toggle Sidebar", "Settings"], query: "se") { $0 }
        XCTAssertEqual(ranked.first, "Settings")
        let words = FuzzyMatch.rank(["Reload Themes", "Open Themes Folder", "Terminal"], query: "ot") { $0 }
        XCTAssertEqual(words.first, "Open Themes Folder")
    }

    func testEqualScoresKeepOriginalOrder() {
        let ranked = FuzzyMatch.rank(["aa1", "aa2", "aa3"], query: "aa") { $0 }
        XCTAssertEqual(ranked, ["aa1", "aa2", "aa3"])
    }
}
