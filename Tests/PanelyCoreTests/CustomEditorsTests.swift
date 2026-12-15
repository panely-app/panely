import PanelyCore
import XCTest

final class CustomEditorsTests: XCTestCase {
    func testParseSkipsBlanksAndDuplicates() {
        XCTAssertEqual(CustomEditors.parse(""), [])
        XCTAssertEqual(CustomEditors.parse(" com.a.One , ,com.b.Two,com.a.One"), ["com.a.One", "com.b.Two"])
    }

    func testAddAndRemove() {
        var stored = CustomEditors.adding("com.a.One", to: "")
        stored = CustomEditors.adding("com.b.Two", to: stored)
        stored = CustomEditors.adding("com.a.One", to: stored)   // already there
        XCTAssertEqual(stored, "com.a.One,com.b.Two")
        XCTAssertEqual(CustomEditors.removing("com.a.One", from: stored), "com.b.Two")
        XCTAssertEqual(CustomEditors.removing("com.x.Missing", from: stored), stored)
    }
}
