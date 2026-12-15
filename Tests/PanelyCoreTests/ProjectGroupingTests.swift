import XCTest
@testable import PanelyCore

final class ProjectGroupingTests: XCTestCase {
    private func entries(_ names: [String]) -> [ProjectGrouping.Entry] {
        names.map { ProjectGrouping.Entry(key: "/p/\($0)", name: $0) }
    }

    func testNewGroupsGetUniqueNames() {
        var grouping = ProjectGrouping()
        let a = grouping.addGroup()
        let b = grouping.addGroup()
        let c = grouping.addGroup(named: "Claude")
        XCTAssertEqual(grouping.groups.map(\.name), ["New Group", "New Group 2", "Claude"])
        XCTAssertEqual(Set([a, b, c]).count, 3)
        grouping.rename(a, to: "Gone")
        grouping.addGroup()
        XCTAssertEqual(grouping.groups.map(\.name), ["Gone", "New Group 2", "Claude", "New Group"])
    }

    func testIconCanBeSetAndCleared() throws {
        var grouping = ProjectGrouping()
        let id = grouping.addGroup()
        XCTAssertNil(grouping.groups[0].icon)
        grouping.setIcon(id, to: "star")
        XCTAssertEqual(grouping.groups[0].icon, "star")
        grouping.setIcon(UUID(), to: "heart")
        XCTAssertEqual(grouping.groups[0].icon, "star")
        let again = try JSONDecoder().decode(ProjectGrouping.self, from: JSONEncoder().encode(grouping))
        XCTAssertEqual(again.groups[0].icon, "star")
        grouping.setIcon(id, to: "  ")
        XCTAssertNil(grouping.groups[0].icon)
        grouping.setColor(id, to: "blue")
        let colored = try JSONDecoder().decode(ProjectGrouping.self, from: JSONEncoder().encode(grouping))
        XCTAssertEqual(colored.groups[0].color, "blue")
        grouping.setColor(id, to: nil)
        XCTAssertNil(grouping.groups[0].color)
    }

    func testRenameTrimsAndIgnoresBlankNames() {
        var grouping = ProjectGrouping()
        let id = grouping.addGroup(named: "Codex")
        grouping.rename(id, to: "  Work  ")
        XCTAssertEqual(grouping.groups[0].name, "Work")
        grouping.rename(id, to: "   ")
        grouping.rename(id, to: "")
        XCTAssertEqual(grouping.groups[0].name, "Work")
        grouping.rename(UUID(), to: "Nobody") // unknown id: nothing happens
        XCTAssertEqual(grouping.groups.map(\.name), ["Work"])
    }

    func testMovingProjectsBetweenGroupsAndOut() {
        var grouping = ProjectGrouping()
        let codex = grouping.addGroup(named: "Codex"), claude = grouping.addGroup(named: "Claude")
        grouping.move("/p/a", to: codex)
        XCTAssertEqual(grouping.group(of: "/p/a"), codex)
        grouping.move("/p/a", to: claude) // a project is in one group at a time
        XCTAssertEqual(grouping.group(of: "/p/a"), claude)
        grouping.move("/p/a", to: nil)
        XCTAssertNil(grouping.group(of: "/p/a"))
        grouping.move("/p/a", to: UUID()) // a group that does not exist
        XCTAssertNil(grouping.group(of: "/p/a"))
    }

    func testDeletingAGroupKeepsItsProjects() {
        var grouping = ProjectGrouping()
        let codex = grouping.addGroup(named: "Codex"), claude = grouping.addGroup(named: "Claude")
        grouping.move("/p/a", to: codex)
        grouping.move("/p/b", to: claude)
        grouping.delete(codex)
        XCTAssertEqual(grouping.groups.map(\.name), ["Claude"])
        XCTAssertNil(grouping.group(of: "/p/a"))
        XCTAssertEqual(grouping.group(of: "/p/b"), claude)
        let layout = grouping.layout(entries(["a", "b"]), filter: "", ascending: true)
        XCTAssertEqual(layout.ungrouped, ["/p/a"])
        XCTAssertEqual(layout.groups.map(\.keys), [["/p/b"]])
    }

    func testForgettingARemovedProject() {
        var grouping = ProjectGrouping()
        let id = grouping.addGroup()
        grouping.move("/p/a", to: id)
        grouping.forget("/p/a")
        XCTAssertNil(grouping.group(of: "/p/a"))
        XCTAssertTrue(grouping.membership.isEmpty)
    }

    func testLayoutSortsInsideGroupsAndAmongTheUngrouped() {
        var grouping = ProjectGrouping()
        let id = grouping.addGroup(named: "Work")
        for name in ["zeta", "alpha"] { grouping.move("/p/\(name)", to: id) }
        let all = entries(["zeta", "mike", "alpha", "bravo"])
        let up = grouping.layout(all, filter: "", ascending: true)
        XCTAssertEqual(up.groups[0].keys, ["/p/alpha", "/p/zeta"])
        XCTAssertEqual(up.ungrouped, ["/p/bravo", "/p/mike"])
        let down = grouping.layout(all, filter: "", ascending: false)
        XCTAssertEqual(down.groups[0].keys, ["/p/zeta", "/p/alpha"])
        XCTAssertEqual(down.ungrouped, ["/p/mike", "/p/bravo"])
    }

    func testEmptyGroupsAreListedAndCollapsedOnesAreClosed() {
        var grouping = ProjectGrouping()
        let empty = grouping.addGroup(named: "Empty"), full = grouping.addGroup(named: "Full")
        grouping.move("/p/a", to: full)
        grouping.toggleCollapsed(full)
        let layout = grouping.layout(entries(["a"]), filter: "", ascending: true)
        XCTAssertEqual(layout.groups.map(\.group.id), [empty, full])
        XCTAssertEqual(layout.groups.map(\.isOpen), [true, false])
        grouping.toggleCollapsed(full)
        XCTAssertEqual(grouping.layout(entries(["a"]), filter: "", ascending: true).groups.map(\.isOpen), [true, true])
    }

    func testSearchFiltersInsideGroupsHidesEmptyOnesAndOpensMatches() {
        var grouping = ProjectGrouping()
        let work = grouping.addGroup(named: "Work"), play = grouping.addGroup(named: "Play")
        grouping.move("/p/api", to: work)
        grouping.move("/p/game", to: play)
        grouping.toggleCollapsed(work) // collapsed, but it has a match
        let layout = grouping.layout(entries(["api", "game", "apple"]), filter: " AP ", ascending: true)
        XCTAssertEqual(layout.groups.map(\.group.name), ["Work"])
        XCTAssertEqual(layout.groups[0].keys, ["/p/api"])
        XCTAssertTrue(layout.groups[0].isOpen)
        XCTAssertEqual(layout.ungrouped, ["/p/apple"])
    }

    func testSavedFormatRoundTrips() throws {
        var grouping = ProjectGrouping()
        let id = grouping.addGroup(named: "Codex")
        grouping.move("ssh://web/srv/app", to: id)
        grouping.toggleCollapsed(id)
        let decoded = try JSONDecoder().decode(ProjectGrouping.self, from: JSONEncoder().encode(grouping))
        XCTAssertEqual(decoded, grouping)
        XCTAssertEqual(decoded.group(of: "ssh://web/srv/app"), id)
        XCTAssertTrue(decoded.groups[0].isCollapsed)
        XCTAssertEqual(try JSONDecoder().decode(ProjectGrouping.self, from: Data("{}".utf8)), ProjectGrouping())
        // A group saved without its open/closed state loads as open.
        let bare = #"{"groups":[{"id":"\#(id.uuidString)","name":"Codex"}]}"#
        XCTAssertEqual(try JSONDecoder().decode(ProjectGrouping.self, from: Data(bare.utf8)).groups[0].isCollapsed, false)
    }
}
