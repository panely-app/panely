import XCTest
@testable import PanelyCore

final class SettingsTests: XCTestCase {
    func testWindowTransparencyRoundTripsAndClamps() {
        var s = AppSettings()
        s.windowTransparency = 140
        s.windowEffect = .glass
        XCTAssertEqual(s.windowTransparency, 100)
        let back = AppSettings(toml: s.toTOML())
        XCTAssertEqual(back.windowTransparency, 100)
        XCTAssertEqual(back.windowEffect, .glass)
        XCTAssertEqual(AppSettings().windowTransparency, 0)
    }

    func testRoundTrip() {
        var s = AppSettings()
        s.darkTheme = "Tokyo \"Night\""
        s.expandSidebar = false
        s.collapsedSidebarStyle = .hidden
        s.sidebarVibrancyLevel = 80
        s.sidebarWidth = 260
        s.fontFamily = "SF Mono"
        s.fontSize = 15
        s.copyOnSelect = true
        s.newPaneDirectory = .currentPane
        s.composerClearAfterSending = true
        s.composerClearOnClose = true
        s.composerFont = "Menlo"
        s.composerLineHeight = 1.5
        s.quickTerminalEnabled = false
        s.quickTerminalShortcut = KeyShortcut(keyCode: 49, option: true, control: true)
        s.quickTerminalWidth = 900
        s.quickTerminalHeight = 500
        s.quickTerminalTransparency = 30
        s.quickTerminalVibrancy = 70
        XCTAssertEqual(AppSettings(toml: s.toTOML()), s)
    }

    func testDefaultsForMissingAndInvalid() {
        let s = AppSettings(toml: "[appearance]\nexpand_sidebar = maybe\ncollapsed_sidebar_style = \"weird\"\n")
        XCTAssertEqual(s, AppSettings())
    }

    func testOldDarkThemeNameIsMigrated() {
        XCTAssertEqual(AppSettings(toml: "[appearance]\ndark_theme = \"Panely Dark\"\n").darkTheme, "Panely")
        XCTAssertEqual(AppSettings(toml: "[appearance]\ndark_theme = \"Calamity\"\n").darkTheme, "Calamity")
        XCTAssertEqual(AppSettings().darkTheme, "Panely")
        XCTAssertEqual(AppSettings().lightTheme, "Panely Light")
    }

    func testClampAndComments() {
        let s = AppSettings(toml: "# hi\n[appearance]\nsidebar_vibrancy_level = 250 # too much\nshow_status_bar = false # off\n")
        XCTAssertEqual(s.sidebarVibrancyLevel, 100)
        XCTAssertFalse(s.showStatusBar)
    }

    func testFontSizeClampedAndDefaults() {
        XCTAssertEqual(AppSettings(toml: "[terminal]\nfont_size = 500\n").fontSize, 72)
        XCTAssertEqual(AppSettings(toml: "[terminal]\nfont_size = 1\n").fontSize, 6)
        XCTAssertEqual(AppSettings().fontFamily, "Menlo")
        XCTAssertEqual(AppSettings(toml: "[terminal]\nnew_pane_directory = \"bogus\"\n").newPaneDirectory, .project)
    }

    func testQuickTerminalClampsAndDefaults() {
        let s = AppSettings(toml: "[quick_terminal]\nwidth = 99999\nheight = 1\ntransparency = 400\nshortcut = \"garbage\"\n")
        XCTAssertEqual(s.quickTerminalWidth, 1200)
        XCTAssertEqual(s.quickTerminalHeight, 280)
        XCTAssertEqual(s.quickTerminalTransparency, 100)
        XCTAssertNil(s.quickTerminalShortcut)
        XCTAssertTrue(s.quickTerminalEnabled)
        var edited = AppSettings()
        edited.quickTerminalWidth = 10
        XCTAssertEqual(edited.quickTerminalWidth, 480)
    }

    func testComposerSettings() {
        XCTAssertEqual(AppSettings().composerLineHeight, 1.2)
        XCTAssertEqual(AppSettings(toml: "[composer]\nline_height = 5.0\n").composerLineHeight, 2.0)
        XCTAssertEqual(AppSettings(toml: "[composer]\nline_height = 0.5\n").composerLineHeight, 1.1)
        XCTAssertEqual(AppSettings(toml: "[composer]\nline_height = 2\n").composerLineHeight, 2.0)
        var s = AppSettings()
        s.composerLineHeight = 9
        XCTAssertEqual(s.composerLineHeight, 2.0)
        XCTAssertEqual(TOML.parse("[a]\nx = 1.5\ny = 3\n")["a"]?["x"], .double(1.5))
        XCTAssertEqual(TOML.parse("[a]\nx = 1.5\ny = 3\n")["a"]?["y"], .int(3))
    }

    func testKeyShortcut() {
        let s = KeyShortcut(keyCode: 49, command: true, option: true)
        XCTAssertEqual(s.serialized, "opt+cmd+49")
        XCTAssertEqual(KeyShortcut(serialized: s.serialized), s)
        XCTAssertEqual(KeyShortcut(serialized: "CTRL+opt+shift+cmd+0"), KeyShortcut(keyCode: 0, command: true, option: true, control: true, shift: true))
        XCTAssertNil(KeyShortcut(serialized: "shift+49"))   // needs ⌘, ⌥ or ⌃
        XCTAssertNil(KeyShortcut(serialized: "49"))
        XCTAssertNil(KeyShortcut(serialized: "cmd+200"))
        XCTAssertNil(KeyShortcut(serialized: "cmd+hyper+49"))
        XCTAssertNil(KeyShortcut(serialized: ""))
    }

    func testSidebarWidthClamped() {
        XCTAssertEqual(AppSettings(toml: "[appearance]\nsidebar_width = 9999\n").sidebarWidth, 420)
        XCTAssertEqual(AppSettings(toml: "[appearance]\nsidebar_width = 5\n").sidebarWidth, 160)
    }

    func testStringWithHashAndEscapes() {
        let t = TOML.parse("[a]\nk = \"x # y \\\"z\\\"\"\n")
        XCTAssertEqual(t["a"]?["k"], .string("x # y \"z\""))
    }
}

final class ShellQuoteTests: XCTestCase {
    func testEscapeMatchesTerminalDropStyle() {
        XCTAssertEqual(ShellQuote.escape("/Users/me/My Pics/a (1).png"), "/Users/me/My\\ Pics/a\\ \\(1\\).png")
        XCTAssertEqual(ShellQuote.escape("/tmp/plain-file_1.png"), "/tmp/plain-file_1.png")
        XCTAssertEqual(ShellQuote.escape("it's"), "it\\'s")
    }

    func testQuote() {
        XCTAssertEqual(ShellQuote.quote("/a b/c.txt"), "'/a b/c.txt'")
        XCTAssertEqual(ShellQuote.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(ShellQuote.quote("$HOME `x` \"y\""), "'$HOME `x` \"y\"'")
        XCTAssertEqual(ShellQuote.quote(""), "''")
    }
}

final class TabArrangementTests: XCTestCase {
    private let ids = (0..<5).map { _ in UUID() }
    private func tabs(pinned: Set<Int> = []) -> [TabInfo] {
        ids.enumerated().map { TabInfo(id: $0.element, isPinned: pinned.contains($0.offset)) }
    }

    func testClosable() {
        let t = tabs(pinned: [0])
        XCTAssertEqual(TabArrangement.closable(in: t, anchor: ids[2], scope: .others), [ids[1], ids[3], ids[4]])
        XCTAssertEqual(TabArrangement.closable(in: t, anchor: ids[2], scope: .left), [ids[1]])
        XCTAssertEqual(TabArrangement.closable(in: t, anchor: ids[2], scope: .right), [ids[3], ids[4]])
        XCTAssertTrue(TabArrangement.closable(in: t, anchor: ids[1], scope: .left).isEmpty) // only a pinned tab to the left
        XCTAssertTrue(TabArrangement.closable(in: t, anchor: ids[4], scope: .right).isEmpty)
        XCTAssertTrue(TabArrangement.closable(in: [TabInfo(id: ids[0])], anchor: ids[0], scope: .others).isEmpty)
        XCTAssertTrue(TabArrangement.closable(in: t, anchor: UUID(), scope: .others).isEmpty)
    }

    func testInsertionNeverEntersPinnedGroup() {
        let t = tabs(pinned: [0, 1])
        XCTAssertEqual(TabArrangement.insertionIndex(in: t, beside: ids[3], side: .left), 3)
        XCTAssertEqual(TabArrangement.insertionIndex(in: t, beside: ids[3], side: .right), 4)
        XCTAssertEqual(TabArrangement.insertionIndex(in: t, beside: ids[0], side: .left), 2)
        XCTAssertEqual(TabArrangement.insertionIndex(in: t, beside: ids[1], side: .right), 2)
        XCTAssertEqual(TabArrangement.insertionIndex(in: tabs(), beside: ids[0], side: .left), 0)
        XCTAssertEqual(TabArrangement.insertionIndex(in: tabs(), beside: UUID(), side: .right), 5)
    }

    func testNormalizedIsStable() {
        let result = TabArrangement.normalized(Array(0..<6)) { $0 % 3 == 0 }
        XCTAssertEqual(result, [0, 3, 1, 2, 4, 5])
    }
}

final class SessionSnapshotTests: XCTestCase {
    private func tab(_ root: SplitNode, focused: UUID, cwd: String = "/p", panes: [UUID: String] = [:]) -> TabSnapshot {
        TabSnapshot(
            title: "t", customTitle: "Custom", color: "blue", isPinned: true, root: root, focused: focused,
            cwd: cwd, paneDirectories: Dictionary(uniqueKeysWithValues: panes.map { ($0.key.uuidString, $0.value) })
        )
    }

    func testRoundTripKeepsLayoutAndMetadata() throws {
        let a = UUID(), b = UUID()
        let root = SplitNode.split(axis: .horizontal, first: .leaf(a), second: .leaf(b))
        let snapshot = SessionSnapshot(
            selectedProject: "/p",
            projects: [ProjectSnapshot(path: "/p", selectedTab: 0, tabs: [tab(root, focused: b, panes: [a: "/x", b: "/y"])])]
        )
        let decoded = try XCTUnwrap(SessionSnapshot.decode(try snapshot.encoded()))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.projects[0].tabs[0].root.leafIDs, [a, b])
        XCTAssertEqual(decoded.projects[0].tabs[0].customTitle, "Custom")
    }

    func testRejectsGarbageAndOtherVersions() throws {
        XCTAssertNil(SessionSnapshot.decode(Data("not json".utf8)))
        XCTAssertNil(SessionSnapshot.decode(Data("{}".utf8)))
        var future = SessionSnapshot(selectedProject: nil, projects: [])
        future.version = 99
        XCTAssertNil(SessionSnapshot.decode(try future.encoded()))
    }

    func testSanitizeRepairsStaleData() {
        let a = UUID(), gone = UUID()
        let t = tab(.leaf(a), focused: gone, cwd: "/deleted", panes: [a: "/deleted/sub", UUID(): "/orphan"])
        let snapshot = SessionSnapshot(selectedProject: "/p", projects: [ProjectSnapshot(path: "/p", selectedTab: 5, tabs: [t])])
        let clean = snapshot.sanitized(directoryExists: { $0 == "/p" || $0 == "/home" }, fallbackDirectory: "/home")
        let repaired = clean.projects[0].tabs[0]
        XCTAssertEqual(repaired.focused, a)
        XCTAssertEqual(repaired.cwd, "/p")                          // deleted folder -> project folder
        XCTAssertEqual(repaired.paneDirectories, [a.uuidString: "/p"])  // orphan dropped, missing folder replaced
        XCTAssertEqual(clean.projects[0].selectedTab, 0)            // out of range -> first tab
    }

    func testSanitizeFallsBackToHomeWhenProjectIsGone() {
        let a = UUID()
        let snapshot = SessionSnapshot(selectedProject: nil, projects: [
            ProjectSnapshot(path: "/gone", selectedTab: 0, tabs: [tab(.leaf(a), focused: a, cwd: "/gone/x")]),
        ])
        let clean = snapshot.sanitized(directoryExists: { $0 == "/home" }, fallbackDirectory: "/home")
        XCTAssertEqual(clean.projects[0].tabs[0].cwd, "/home")
    }

    func testSanitizeDropsTabsThatShareAPane() {
        let a = UUID()
        let first = tab(.leaf(a), focused: a), second = tab(.leaf(a), focused: a)
        let snapshot = SessionSnapshot(selectedProject: nil, projects: [
            ProjectSnapshot(path: "/p", selectedTab: 1, tabs: [first, second]),
        ])
        let clean = snapshot.sanitized(directoryExists: { _ in true }, fallbackDirectory: "/")
        XCTAssertEqual(clean.projects[0].tabs.count, 1)
        XCTAssertEqual(clean.projects[0].selectedTab, 0)
    }

    func testSanitizeDropsTabWithRepeatedPaneInsideItsOwnTree() {
        let a = UUID()
        let root = SplitNode.split(axis: .vertical, first: .leaf(a), second: .leaf(a))
        let snapshot = SessionSnapshot(selectedProject: nil, projects: [
            ProjectSnapshot(path: "/p", selectedTab: 0, tabs: [tab(root, focused: a)]),
        ])
        let clean = snapshot.sanitized(directoryExists: { _ in true }, fallbackDirectory: "/")
        XCTAssertTrue(clean.projects[0].tabs.isEmpty)
        XCTAssertNil(clean.projects[0].selectedTab)
    }
}

final class ShellChoiceTests: XCTestCase {
    func testChosenShellWinsWhenItExists() {
        let ok: (String) -> Bool = { $0 == "/bin/fish" || $0 == "/bin/zsh" }
        XCTAssertEqual(ShellChoice.resolve(setting: "/bin/fish", environment: ["SHELL": "/bin/zsh"], isExecutable: ok), "/bin/fish")
        XCTAssertEqual(ShellChoice.resolve(setting: "/gone/sh", environment: ["SHELL": "/bin/zsh"], isExecutable: ok), "/bin/zsh")
        XCTAssertEqual(ShellChoice.resolve(setting: "", environment: [:], isExecutable: { _ in false }), "/bin/zsh")
    }

    func testEtcShellsParsing() {
        let text = "# comment\n\n/bin/bash\n/bin/zsh\n/usr/bin/missing\nnot-absolute\n"
        XCTAssertEqual(ShellChoice.installed(etcShells: text, isExecutable: { $0 != "/usr/bin/missing" }), ["/bin/bash", "/bin/zsh"])
    }

    func testShellSettingRoundTrips() {
        var s = AppSettings()
        s.shell = "/opt/homebrew/bin/fish"
        XCTAssertEqual(AppSettings(toml: s.toTOML()).shell, "/opt/homebrew/bin/fish")
        XCTAssertEqual(AppSettings().shell, "")
    }
}
