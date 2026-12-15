import XCTest
@testable import PanelyCore

final class TerminalLinkResolverTests: XCTestCase {
    /// A pretend disk: value true is a folder, false a file.
    private func probe(_ disk: [String: Bool]) -> TerminalLinkResolver.Probe { { disk[$0] } }

    func testRelativeFolderIsFoundUnderTheShellsFolderFirst() {
        let disk = ["/work/app/store/out/en": true, "/work/store/out/en": true]
        let target = TerminalLinkResolver.resolve("store/out/en/", roots: ["/work/app", "/work"], probe: probe(disk))
        XCTAssertEqual(target, .init(path: "/work/app/store/out/en", line: nil, column: nil, isDirectory: true))
    }

    func testFallsBackToTheProjectFolder() {
        let disk = ["/work/store/out/de": true]
        let target = TerminalLinkResolver.resolve("store/out/de/", roots: ["/work/app/sub", "/work"], probe: probe(disk))
        XCTAssertEqual(target?.path, "/work/store/out/de")
        XCTAssertEqual(target?.isDirectory, true)
    }

    func testMissingPathIsNotALink() {
        XCTAssertNil(TerminalLinkResolver.resolve("and/or", roots: ["/work"], probe: probe(["/work/store": true])))
        XCTAssertNil(TerminalLinkResolver.resolve("store/out/en/", roots: [], probe: probe(["/work/store/out/en": true])))
    }

    func testAbsoluteAndHomePathsIgnoreTheRoots() {
        let home = NSHomeDirectory()
        let disk = ["/etc/hosts": false, home + "/notes.md": false]
        XCTAssertEqual(TerminalLinkResolver.resolve("/etc/hosts", roots: ["/work"], probe: probe(disk))?.path, "/etc/hosts")
        XCTAssertEqual(TerminalLinkResolver.resolve("~/notes.md", roots: ["/work"], probe: probe(disk))?.path, home + "/notes.md")
    }

    func testLineAndColumnAreSplitOff() {
        let disk = ["/work/Sources/A.swift": false]
        XCTAssertEqual(
            TerminalLinkResolver.resolve("Sources/A.swift:12:5", roots: ["/work"], probe: probe(disk)),
            .init(path: "/work/Sources/A.swift", line: 12, column: 5, isDirectory: false)
        )
        XCTAssertEqual(TerminalLinkResolver.resolve("Sources/A.swift:7", roots: ["/work"], probe: probe(disk))?.line, 7)
        // A file whose real name ends in digits is not split.
        let odd = ["/work/log:12": false]
        XCTAssertEqual(TerminalLinkResolver.resolve("log:12", roots: ["/work"], probe: probe(odd))?.line, nil)
    }

    func testSentencePunctuationStuckToThePathIsDropped() {
        let disk = ["/work/store/out/en": true]
        for printed in ["store/out/en.", "store/out/en,", "store/out/en/.", "store/out/en/)."] {
            XCTAssertEqual(TerminalLinkResolver.resolve(printed, roots: ["/work"], probe: probe(disk))?.path,
                           "/work/store/out/en", printed)
        }
        // A real name that ends in a dot wins over trimming.
        let dotted = ["/work/archive.": false, "/work/archive": true]
        XCTAssertEqual(TerminalLinkResolver.resolve("archive.", roots: ["/work"], probe: probe(dotted))?.isDirectory, false)
    }

    func testRealDiskProbe() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panely-link-\(UUID().uuidString)")
        let nested = dir.appendingPathComponent("store/out/en")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "x".write(to: nested.appendingPathComponent("card.png"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let folder = try XCTUnwrap(TerminalLinkResolver.resolve("store/out/en/", roots: [dir.path]))
        XCTAssertTrue(folder.isDirectory)
        let file = try XCTUnwrap(TerminalLinkResolver.resolve("store/out/en/card.png:3", roots: [dir.path]))
        XCTAssertFalse(file.isDirectory)
        XCTAssertEqual(file.line, 3)
        XCTAssertNil(TerminalLinkResolver.resolve("store/out/fr/", roots: [dir.path]))
    }
}
