import AppKit
import PanelyCore
import SwiftUI

struct IDEApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let url: URL
    var id: String { bundleID }

    var icon: NSImage {
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}

enum IDECatalog {
    private static let known: [(name: String, bundleIDs: [String])] = [
        ("VS Code", ["com.microsoft.VSCode"]),
        ("VS Code Insiders", ["com.microsoft.VSCodeInsiders"]),
        ("Cursor", ["com.todesktop.230313mzl4w4u92"]),
        ("Windsurf", ["com.exafunction.windsurf"]),
        ("Antigravity", ["com.google.antigravity", "com.google.antigravity-ide"]),
        ("VSCodium", ["com.vscodium"]),
        ("Zed", ["dev.zed.Zed"]),
        ("Xcode", ["com.apple.dt.Xcode"]),
        ("Android Studio", ["com.google.android.studio"]),
        ("IntelliJ IDEA", ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]),
        ("WebStorm", ["com.jetbrains.WebStorm"]),
        ("PyCharm", ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]),
        ("PhpStorm", ["com.jetbrains.PhpStorm"]),
        ("GoLand", ["com.jetbrains.goland"]),
        ("RustRover", ["com.jetbrains.rustrover"]),
        ("CLion", ["com.jetbrains.CLion"]),
        ("Rider", ["com.jetbrains.rider"]),
        ("Fleet", ["fleet.app"]),
        ("Sublime Text", ["com.sublimetext.4", "com.sublimetext.3"]),
        ("Nova", ["com.panic.Nova"]),
        ("BBEdit", ["com.barebones.bbedit"]),
    ]

    /// The editors from the list that are installed on this Mac, then the ones the person added.
    static func installed(custom: [String] = []) -> [IDEApp] {
        let builtIn = known.compactMap { entry -> IDEApp? in
            for id in entry.bundleIDs {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    return IDEApp(bundleID: id, name: entry.name, url: url)
                }
            }
            return nil
        }
        let taken = Set(builtIn.map(\.bundleID))
        let added = custom.filter { !taken.contains($0) }.compactMap { id -> IDEApp? in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return IDEApp(bundleID: id, name: displayName(of: url), url: url)
        }
        return builtIn + added
    }

    static func displayName(of url: URL) -> String {
        let bundle = Bundle(url: url)
        let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        return name ?? url.deletingPathExtension().lastPathComponent
    }

    /// Asks for an app in /Applications; returns its bundle ID, or nil when cancelled or not an app.
    @MainActor
    static func pickApp() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Add Editor"
        panel.prompt = "Add"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// "Open with" in the tab bar: the icon opens the active terminal's folder in the chosen editor, the arrow picks another one.
struct OpenWithButton: View {
    @Environment(\.palette) private var p
    let project: String
    @AppStorage("openWithApp") private var preferred = ""
    @AppStorage("customEditors") private var customEditors = ""
    @State private var apps: [IDEApp] = []
    @State private var hovering = false

    private var current: IDEApp? { apps.first { $0.bundleID == preferred } ?? apps.first }

    var body: some View {
        HStack(spacing: 0) {
            Button { if let current { open(current) } } label: {
                Group {
                    if let current { Image(nsImage: current.icon).resizable() } else { Image(systemName: "folder").foregroundStyle(p.dim) }
                }
                .frame(width: 16, height: 16)
                .padding(.leading, 6).padding(.trailing, 4).frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(current.map { "Open this terminal's folder in \($0.name)" } ?? "No supported editor found")
            .disabled(current == nil)

            Menu {
                ForEach(apps) { app in
                    Button { preferred = app.bundleID; open(app) } label: {
                        Text(app.name)
                        Image(nsImage: app.icon)
                    }
                }
                if !apps.isEmpty { Divider() }
                Button("Add Editor…") { addEditor() }
                let added = apps.filter { CustomEditors.parse(customEditors).contains($0.bundleID) }
                if !added.isEmpty {
                    Menu("Remove Editor") {
                        ForEach(added) { app in
                            Button(app.name) { removeEditor(app.bundleID) }
                        }
                    }
                }
                Divider()
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project)])
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(project, forType: .string)
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.dim)
                    .frame(width: 16, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open this terminal's folder with…")
        }
        .background(hovering ? p.hover : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .padding(.trailing, 4)
        .onAppear(perform: reload)
        .onChange(of: customEditors) { _, _ in reload() }
    }

    private func reload() {
        apps = IDECatalog.installed(custom: CustomEditors.parse(customEditors))
    }

    private func addEditor() {
        guard let id = IDECatalog.pickApp() else { return }
        customEditors = CustomEditors.adding(id, to: customEditors)
        preferred = id
    }

    private func removeEditor(_ id: String) {
        customEditors = CustomEditors.removing(id, from: customEditors)
        if preferred == id { preferred = "" }
    }

    private func open(_ app: IDEApp) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let folder = URL(fileURLWithPath: project)
        // Xcode wants the workspace or project, not the folder around it.
        let target = app.bundleID == "com.apple.dt.Xcode" ? (XcodeProjectLocator.find(in: folder) ?? folder) : folder
        NSWorkspace.shared.open([target], withApplicationAt: app.url, configuration: configuration)
    }
}
