import XCTest
@testable import PanelyCore

final class RemoteFilesTests: XCTestCase {
    func testListCommandGoesToTheFolderPrintsItAndListsIt() {
        XCTAssertEqual(RemoteFiles.listCommand(path: "/srv/app", showHidden: false), "cd '/srv/app' && pwd && ls -1pL")
        XCTAssertEqual(RemoteFiles.listCommand(path: "~", showHidden: true), "cd ~ && pwd && ls -1ApL")
    }

    func testParseSplitsFoldersAndFiles() {
        let listing = RemoteFiles.parse("/srv/app\nsrc/\ndocker-compose.yml\nREADME.md\n")
        XCTAssertEqual(listing?.folder, "/srv/app")
        XCTAssertEqual(listing?.entries, [
            .init(path: "/srv/app/src", name: "src", isDirectory: true),
            .init(path: "/srv/app/docker-compose.yml", name: "docker-compose.yml", isDirectory: false),
            .init(path: "/srv/app/README.md", name: "README.md", isDirectory: false),
        ])
    }

    func testParseKeepsSpacesAndHandlesTheRootFolder() {
        let listing = RemoteFiles.parse("/\nmy dir/\n")
        XCTAssertEqual(listing?.entries, [.init(path: "/my dir", name: "my dir", isDirectory: true)])
    }

    func testEmptyFolderIsAListingWithNoEntries() {
        XCTAssertEqual(RemoteFiles.parse("/srv/app\n")?.entries, [])
    }

    func testOutputWithoutAFolderLineIsNotAListing() {
        XCTAssertNil(RemoteFiles.parse(""))
        XCTAssertNil(RemoteFiles.parse("bash: warning: something\n"))
    }

    func testUnreachableHostThrowsWithoutHanging() {
        XCTAssertThrowsError(try RemoteFiles.list(host: "-oProxyCommand=x", path: "/", showHidden: false))
    }
}
