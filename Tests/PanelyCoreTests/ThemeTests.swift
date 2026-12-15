import XCTest
@testable import PanelyCore

final class ThemeTests: XCTestCase {
    func testHexParsing() {
        XCTAssertEqual(HexColor(string: "#2B2534")?.hex, 0x2B2534)
        XCTAssertEqual(HexColor(string: "ff00aa")?.string, "#FF00AA")
        XCTAssertNil(HexColor(string: "nope"))
    }

    func testMix() {
        XCTAssertEqual(HexColor.white.mixed(with: .black, 0.5), HexColor(r: 128, g: 128, b: 128))
        XCTAssertEqual(HexColor.white.mixed(with: .black, 0), .white)
    }

    func testJSONRoundTrip() throws {
        let data = try JSONEncoder().encode(ThemeDefinition.panelyDark)
        XCTAssertEqual(try JSONDecoder().decode(ThemeDefinition.self, from: data), .panelyDark)
    }

    func testRejectsWrongAnsiCount() {
        let json = ##"{"name":"x","background":"#000000","foreground":"#ffffff","ansi":["#000000"]}"##
        XCTAssertThrowsError(try JSONDecoder().decode(ThemeDefinition.self, from: Data(json.utf8)))
    }

    func testGhosttyImport() {
        let text = """
        # comment
        palette = 0=#21222c
        palette = 4=#bd93f9
        background = 282a36
        foreground = #f8f8f2
        selection-background = 44475a
        """
        let t = ThemeDefinition.parseGhostty(name: "Test", text: text)
        XCTAssertEqual(t?.background.hex, 0x282A36)
        XCTAssertEqual(t?.ansi[0].hex, 0x21222C)
        XCTAssertEqual(t?.accent.hex, 0xBD93F9)
        XCTAssertEqual(t?.ansi.count, 16)
        XCTAssertNil(ThemeDefinition.parseGhostty(name: "Bad", text: "palette = 0=#000000"))
    }

    func testBuiltInThemesAreValid() {
        let themes = ThemeDefinition.builtIn
        XCTAssertEqual(themes.count, 10)
        XCTAssertEqual(Set(themes.map(\.name)).count, themes.count)  // no duplicate names
        XCTAssertTrue(themes.allSatisfy { $0.ansi.count == 16 })
        XCTAssertEqual(ThemeDefinition.panelyDark.name, "Panely")
        XCTAssertEqual(ThemeDefinition.panelyLight.name, "Panely Light")
        XCTAssertTrue(ThemeDefinition.panelyDark.isDark)
        XCTAssertFalse(ThemeDefinition.panelyLight.isDark)
    }

    func testBuiltInThemesAreReadable() {
        for t in ThemeDefinition.builtIn {
            XCTAssertGreaterThanOrEqual(t.foreground.contrast(with: t.background), 7, t.name)
            XCTAssertGreaterThanOrEqual(t.accent.contrast(with: t.background), 4.5, t.name)
            XCTAssertGreaterThanOrEqual(t.foreground.contrast(with: t.selection), 4.5, t.name)
            for i in [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14] {
                XCTAssertGreaterThanOrEqual(t.ansi[i].contrast(with: t.background), 4.5, "\(t.name) ansi \(i)")
            }
            XCTAssertLessThan(t.ansi[0].relativeLuminance, t.ansi[7].relativeLuminance, "\(t.name): black is darker than white")
            XCTAssertGreaterThanOrEqual(t.dim.contrast(with: t.background), 4.5, "\(t.name) dim text")
        }
    }

    func testOKLabRoundTrip() {
        for hex: UInt32 in [0x000000, 0xFFFFFF, 0x191520, 0xB484E8, 0x67BB75, 0x808080] {
            let c = HexColor(hex: hex)
            XCTAssertEqual(HexColor(c.oklab), c)
        }
        XCTAssertEqual(HexColor.black.contrast(with: .white), 21, accuracy: 0.01)
    }

    func testInterfaceColorsStepAwayFromTheBackground() {
        for t in [ThemeDefinition.panelyDark, .panelyLight] {
            let bg = t.background.oklab.l
            let away: (HexColor) -> Double = { abs($0.oklab.l - bg) }
            XCTAssertEqual(t.chrome, t.background)
            XCTAssertLessThan(away(t.raised), away(t.hover), t.name)
            XCTAssertLessThan(away(t.hover), away(t.selected), t.name)
            XCTAssertLessThan(away(t.selected), away(t.border), t.name)
            // Surfaces go up on dark themes and down on light ones.
            XCTAssertEqual(t.selected.oklab.l > bg, t.isDark, t.name)
            XCTAssertGreaterThan(t.text.contrast(with: t.background), t.dim.contrast(with: t.background))
            XCTAssertGreaterThan(t.dim.contrast(with: t.background), t.faint.contrast(with: t.background))
        }
        XCTAssertEqual(ThemeDefinition.panelyDark.accentForeground, .black)  // light violet accent
        XCTAssertEqual(ThemeDefinition.panelyLight.accentForeground, .white) // deep violet accent
        var t = ThemeDefinition.panelyDark
        t.accent = HexColor(hex: 0x1E2A80)
        XCTAssertEqual(t.accentForeground, .white)
    }

    func testThemeNamesAndMerging() {
        XCTAssertEqual(ThemeCatalog.themeName(forFile: "Dracula.conf"), "Dracula")
        XCTAssertEqual(ThemeCatalog.themeName(forFile: "Nord.theme"), "Nord")
        XCTAssertEqual(ThemeCatalog.themeName(forFile: "Hopscotch.256"), "Hopscotch.256")
        XCTAssertEqual(ThemeCatalog.themeName(forFile: ".conf"), ".conf")
        var custom = ThemeDefinition.panelyDark
        custom.name = "Zed"
        var override = ThemeDefinition.panelyLight
        override.name = "Panely"                              // a user theme replaces a bundled one
        let merged = ThemeCatalog.merged([custom, .panelyLight], [override])
        XCTAssertEqual(merged.map(\.name), ["Panely", "Panely Light", "Zed"])
        XCTAssertEqual(merged[0], override)
    }
}
