import AppKit
import PanelyCore
import SwiftUI
import WebKit

enum TextFile {
    static let sizeLimit = 5 * 1024 * 1024

    /// The contents of a plain UTF-8 text file small enough to edit; nil for anything else.
    static func read(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              (attributes[.size] as? Int ?? 0) <= sizeLimit,
              let data = FileManager.default.contents(atPath: path),
              !data.prefix(8192).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

/// Forwards script messages without keeping the controller alive through the web view.
private final class EditorMessageProxy: NSObject, WKScriptMessageHandler {
    weak var controller: EditorController?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        MainActor.assumeIsolated { controller?.handle(type: type, body: body) }
    }
}

/// One open file: a CodeMirror editor inside a web view, saved back to disk on ⌘S.
@MainActor
final class EditorController: NSObject {
    let path: String
    let webView: WKWebView
    private(set) var isDirty = false
    var onDirtyChange: ((Bool) -> Void)?
    private var pageReady = false
    private var pendingLine: Int?
    private var pendingColumn: Int?
    private var themeJSON: [String: Any]?
    private var diskDate: Date?
    private var usesCRLF = false
    private var initialContent = ""

    init(path: String, content: String, line: Int?, column: Int?) {
        self.path = path
        let proxy = EditorMessageProxy()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(proxy, name: "panely")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        proxy.controller = self
        webView.setValue(false, forKey: "drawsBackground")
        usesCRLF = content.contains("\r\n")
        initialContent = content
        pendingLine = line
        pendingColumn = column
        diskDate = TextFile.modificationDate(path)
        if let folder = Bundle.main.url(forResource: "Editor", withExtension: nil) {
            webView.loadFileURL(folder.appendingPathComponent("editor.html"), allowingReadAccessTo: folder)
        }
    }

    func handle(type: String, body: [String: Any]) {
        switch type {
        case "ready":
            pageReady = true
            applyThemeIfReady()
            webView.callAsyncJavaScript(
                "panely.load(arg)",
                arguments: ["arg": [
                    "content": initialContent, "filename": (path as NSString).lastPathComponent,
                    "line": (pendingLine as Any?) ?? NSNull(), "column": (pendingColumn as Any?) ?? NSNull(),
                ] as [String: Any]],
                in: nil, in: .page, completionHandler: nil
            )
            initialContent = ""
            pendingLine = nil
            pendingColumn = nil
        case "dirty":
            isDirty = body["value"] as? Bool ?? false
            onDirtyChange?(isDirty)
        case "save":
            save()
        default:
            break
        }
    }

    func applyTheme(_ theme: ThemeDefinition, settings: AppSettings) {
        func css(_ c: HexColor) -> String { c.string }
        let selection = theme.selection
        themeJSON = [
            "dark": theme.isDark, "bg": css(theme.background), "chrome": css(theme.chrome), "fg": css(theme.foreground),
            "dim": css(theme.dim), "border": css(theme.border), "hover": css(theme.hover),
            "selection": "rgba(\(selection.r), \(selection.g), \(selection.b), 0.45)",
            "accent": css(theme.accent), "accentForeground": css(theme.accentForeground),
            "font": "\"\(settings.fontFamily)\", ui-monospace, Menlo, monospace", "fontSize": settings.fontSize,
        ]
        applyThemeIfReady()
    }

    private func applyThemeIfReady() {
        guard pageReady, let themeJSON else { return }
        webView.callAsyncJavaScript("panely.setTheme(arg)", arguments: ["arg": themeJSON], in: nil, in: .page, completionHandler: nil)
    }

    func goto(line: Int, column: Int?) {
        guard pageReady else { pendingLine = line; pendingColumn = column; return }
        webView.callAsyncJavaScript(
            "panely.goto(line, column)", arguments: ["line": line, "column": column ?? 1],
            in: nil, in: .page, completionHandler: nil
        )
    }

    func focus() {
        webView.window?.makeFirstResponder(webView)
        webView.evaluateJavaScript("panely.focus()", completionHandler: nil)
    }

    func find() {
        webView.window?.makeFirstResponder(webView)
        webView.evaluateJavaScript("panely.find()", completionHandler: nil)
    }

    func save(then completion: ((Bool) -> Void)? = nil) {
        webView.evaluateJavaScript("panely.content()") { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, var text = result as? String else { completion?(false); return }
                if self.usesCRLF { text = text.replacingOccurrences(of: "\n", with: "\r\n") }
                do {
                    try Data(text.utf8).write(to: URL(fileURLWithPath: self.path))
                    self.diskDate = TextFile.modificationDate(self.path)
                    self.webView.evaluateJavaScript("panely.markSaved()", completionHandler: nil)
                    completion?(true)
                } catch {
                    NSAlert(error: error).runModal()
                    completion?(false)
                }
            }
        }
    }

    /// Picks up edits made elsewhere (an agent in the terminal, another editor) while nothing is unsaved.
    func reloadIfChangedOnDisk() {
        guard pageReady, !isDirty, let date = TextFile.modificationDate(path), date != diskDate,
              let text = TextFile.read(path) else { return }
        diskDate = date
        usesCRLF = text.contains("\r\n")
        webView.callAsyncJavaScript("panely.reload(arg)", arguments: ["arg": text], in: nil, in: .page, completionHandler: nil)
    }
}

struct EditorPane: NSViewRepresentable {
    let controller: EditorController
    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// An editor split with a title bar: the file, a dot while it has unsaved changes, and a close button
/// (which asks first when there is something unsaved, like ⌘W does).
struct EditorPaneView: View {
    @Environment(\.palette) private var p
    /// Observed so the dot follows `hasUnsavedChanges`, which the workspace publishes when an editor's state changes.
    @ObservedObject var workspace: Workspace
    let pane: UUID
    let controller: EditorController

    private var folder: String {
        let directory = ((controller.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return directory
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(p.dim)
                Text((controller.path as NSString).lastPathComponent)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                if controller.isDirty {
                    Circle().fill(p.dim).frame(width: 7, height: 7).help("Unsaved changes (⌘S to save)")
                }
                Text(folder).font(.system(size: 11)).foregroundStyle(p.faint).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 4)
                IconButton(systemName: "xmark") { workspace.closePane(pane) }.help("Close (⌘W)")
            }
            .padding(.leading, 12).padding(.trailing, 4).frame(height: 30)
            .background(p.chrome)
            Rectangle().fill(p.border).frame(height: 1)
            EditorPane(controller: controller)
        }
        .background(p.background)
    }
}
