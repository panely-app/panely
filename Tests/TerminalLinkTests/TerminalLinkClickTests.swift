import AppKit
import SwiftTerm
import XCTest
@testable import Panely

/// Drives a real `TerminalView` with synthetic mouse events, the way a ⌘+click on a link in the output arrives.
@MainActor
final class TerminalLinkClickTests: XCTestCase {
    private final class Recorder: TerminalViewDelegate {
        var opened: [String] = []
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { opened.append(link) }
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    private static let nextOutput = [
        "   ▲ Next.js 16.0.0 (Turbopack)",
        "   - Local:         http://localhost:3000",
        "   - Network:       http://192.168.179.141:3000",
        "",
    ].joined(separator: "\r\n")

    private struct Rig {
        let window: NSWindow
        let view: TerminalView
        let recorder: Recorder
        let cell: CGSize

        /// Window coordinates of the middle of the cell at `column`, `row` (row 0 is the top line).
        func point(column: Int, row: Int) -> CGPoint {
            CGPoint(x: (CGFloat(column) + 0.5) * cell.width, y: view.frame.height - (CGFloat(row) + 0.5) * cell.height)
        }

        func event(_ type: NSEvent.EventType, at point: CGPoint, flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseUp || type == .mouseMoved ? 0 : 1
            )!
        }

        func click(at point: CGPoint, flags: NSEvent.ModifierFlags = [.command], hoverFirst: Bool) {
            if hoverFirst { view.mouseMoved(with: event(.mouseMoved, at: point, flags: flags)) }
            view.mouseDown(with: event(.leftMouseDown, at: point, flags: flags))
            view.mouseUp(with: event(.leftMouseUp, at: point, flags: flags))
        }
    }

    private func makeRig(output: String, validator: (@Sendable (String) -> Bool)? = nil) -> Rig {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let recorder = Recorder()
        view.terminalDelegate = recorder
        view.implicitPathValidator = validator
        window.contentView = view
        window.orderFrontRegardless()
        view.feed(text: output)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))

        // The cell size SwiftTerm uses: advance of "W", snapped to device pixels, and the line height.
        let scale = window.backingScaleFactor
        let font = view.font
        let advance = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let cell = CGSize(width: (advance * scale).rounded() / scale, height: ceil(height * scale) / scale)
        return Rig(window: window, view: view, recorder: recorder, cell: cell)
    }

    private func column(of text: String, in line: String) -> Int {
        line.distance(from: line.startIndex, to: line.range(of: text)!.lowerBound)
    }

    func testCommandClickOnTheLocalURLOpensIt() {
        let rig = makeRig(output: Self.nextOutput)
        let line = "   - Local:         http://localhost:3000"
        rig.click(at: rig.point(column: column(of: "localhost", in: line), row: 1), hoverFirst: true)
        XCTAssertEqual(rig.recorder.opened, ["http://localhost:3000"])
    }

    func testCommandClickWithoutHoveringFirstOpensTheLink() {
        let rig = makeRig(output: Self.nextOutput)
        let line = "   - Network:       http://192.168.179.141:3000"
        rig.click(at: rig.point(column: column(of: "192", in: line), row: 2), hoverFirst: false)
        XCTAssertEqual(rig.recorder.opened, ["http://192.168.179.141:3000"])
    }

    func testPlainClickDoesNotOpenALink() {
        let rig = makeRig(output: Self.nextOutput)
        let line = "   - Local:         http://localhost:3000"
        rig.click(at: rig.point(column: column(of: "localhost", in: line), row: 1), flags: [], hoverFirst: true)
        XCTAssertTrue(rig.recorder.opened.isEmpty)
    }

    func testCommandClickOnAFolderWithoutADotOpensItWhenItExists() {
        let text = "Dosyalar yerelde store/out/en/ ve store/out/de/ altında duruyor."
        let rig = makeRig(output: text, validator: { $0 == "store/out/en/" || $0 == "store/out/de/" })
        rig.click(at: rig.point(column: column(of: "store/out/de/", in: text) + 2, row: 0), hoverFirst: true)
        XCTAssertEqual(rig.recorder.opened, ["store/out/de/"])
    }
}

/// The same clicks on Panely's own terminal view, so the whole path from the click to `NSWorkspace` is covered.
@MainActor
final class PanelyTerminalLinkTests: XCTestCase {
    private var opened: [URL] = []
    private var directories: [URL] = []

    override func setUp() {
        opened = []
        TerminalLink.openURL = { [unowned self] in self.opened.append($0) }
    }

    override func tearDown() {
        TerminalLink.openURL = { NSWorkspace.shared.open($0) }
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        directories = []
    }

    private func makeView(output: String, roots: [String] = []) -> (RemoteTerminalView, NSWindow, CGSize) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let view = RemoteTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        view.linkRoots.value = roots
        window.contentView = view
        window.orderFrontRegardless()
        view.feed(text: output)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let scale = window.backingScaleFactor
        let font = view.font
        let advance = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return (view, window, CGSize(width: (advance * scale).rounded() / scale, height: ceil(height * scale) / scale))
    }

    private func commandClick(_ view: RemoteTerminalView, _ window: NSWindow, cell: CGSize, column: Int, row: Int) {
        let point = CGPoint(x: (CGFloat(column) + 0.5) * cell.width, y: view.frame.height - (CGFloat(row) + 0.5) * cell.height)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1,
                pressure: type == .leftMouseDown ? 1 : 0
            )!
        }
        view.mouseMoved(with: event(.mouseMoved))
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
    }

    func testCommandClickOnTheDevServerURLOpensItInTheBrowser() {
        let output = ["   ▲ Next.js 16.0.0 (Turbopack)", "   - Local:         http://localhost:3000", ""].joined(separator: "\r\n")
        let (view, window, cell) = makeView(output: output)
        commandClick(view, window, cell: cell, column: 25, row: 1)
        XCTAssertEqual(opened, [URL(string: "http://localhost:3000")!])
    }

    func testCommandClickOnAFolderWithoutADotOpensTheFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panely-click-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("store/out/en"), withIntermediateDirectories: true)
        directories.append(dir)
        let text = "Dosyalar yerelde store/out/en/ ve store/out/de/ altında duruyor."
        let (view, window, cell) = makeView(output: text, roots: [dir.path])
        // `en` exists, so it is a link; `de` does not, so clicking it does nothing.
        commandClick(view, window, cell: cell, column: 22, row: 0)
        commandClick(view, window, cell: cell, column: 36, row: 0)
        XCTAssertEqual(opened.map(\.path), [dir.appendingPathComponent("store/out/en").path])
    }
}
