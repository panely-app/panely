import XCTest
@testable import PanelyCore

final class XcodeProjectLocatorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("panely-xc-\(UUID().uuidString)/MyApp")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func make(_ paths: String...) throws {
        for path in paths {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    private func found(_ maxDepth: Int = 2) -> String? {
        // The temporary folder is reached through a /var -> /private/var link, so compare resolved paths.
        let base = root.resolvingSymlinksInPath().path + "/"
        return XcodeProjectLocator.find(in: root, maxDepth: maxDepth).map {
            $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "")
        }
    }

    func testWorkspaceBeatsProjectInTheSameFolder() throws {
        try make("MyApp.xcodeproj", "MyApp.xcworkspace", "Pods.xcodeproj")
        XCTAssertEqual(found(), "MyApp.xcworkspace")
    }

    func testProjectWhenThereIsNoWorkspace() throws {
        try make("MyApp.xcodeproj", "Sources")
        XCTAssertEqual(found(), "MyApp.xcodeproj")
    }

    func testPodsProjectIsNeverChosen() throws {
        try make("Pods.xcodeproj")
        XCTAssertNil(found())
        try make("Real.xcodeproj")
        XCTAssertEqual(found(), "Real.xcodeproj")
    }

    func testNothingToOpen() throws {
        try make("Sources", "README")
        XCTAssertNil(found())
    }

    func testPrefersTheOneNamedLikeTheFolderThenAlphabetical() throws {
        try make("Alpha.xcworkspace", "MyApp.xcworkspace", "Beta.xcworkspace")
        XCTAssertEqual(found(), "MyApp.xcworkspace")
        try FileManager.default.removeItem(at: root.appendingPathComponent("MyApp.xcworkspace"))
        XCTAssertEqual(found(), "Alpha.xcworkspace")
    }

    func testLooksInSubfoldersOnlyWhenTheRootHasNone() throws {
        try make("ios/App.xcworkspace", "ios/App.xcodeproj", "docs")
        XCTAssertEqual(found(), "ios/App.xcworkspace")
        try make("Root.xcodeproj")
        XCTAssertEqual(found(), "Root.xcodeproj", "a project at the root beats a workspace one level down")
    }

    func testDepthLimitAndSkippedFolders() throws {
        try make("a/b/c/Deep.xcodeproj", "node_modules/pkg/Dep.xcodeproj", "Pods/Dep.xcworkspace", "build/Out.xcodeproj")
        XCTAssertNil(found(2))
        XCTAssertEqual(found(3), "a/b/c/Deep.xcodeproj")
    }

    func testDoesNotLookInsideProjectBundles() throws {
        // Every .xcodeproj holds its own project.xcworkspace; that one must not be reported.
        try make("Only.xcodeproj/project.xcworkspace")
        XCTAssertEqual(found(), "Only.xcodeproj")
    }
}
