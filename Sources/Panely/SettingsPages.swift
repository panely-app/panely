import AppKit
import PanelyCore
import SwiftUI

// MARK: Default shell

struct ShellPicker: View {
    @Environment(\.palette) private var p
    @Binding var selection: String

    private var shells: [String] {
        let text = (try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? ""
        return ShellChoice.installed(etcShells: text)
    }

    var body: some View {
        Menu {
            Button("System default") { selection = "" }
            Divider()
            ForEach(shells, id: \.self) { shell in
                Button(shell) { selection = shell }
            }
        } label: {
            Text(selection.isEmpty ? "System default" : selection)
                .font(.system(size: 12)).foregroundStyle(p.text).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

// MARK: Keyboard

struct KeyboardPage: View {
    @Environment(\.palette) private var p

    private static let groups: [(String, [(String, String)])] = [
        ("Tabs and panes", [
            ("New Tab", "⌘T"), ("Close Pane", "⌘W"), ("Close Tab", "⇧⌘W"),
            ("Split Right", "⌘D"), ("Split Down", "⇧⌘D"),
            ("Next Tab", "⇧⌘]"), ("Previous Tab", "⇧⌘["),
        ]),
        ("Projects", [("Add Project", "⌘O"), ("Command Palette", "⇧⌘P")]),
        ("Terminal", [
            ("Find", "⌘F"), ("Find Next", "⌘G"), ("Find Previous", "⇧⌘G"),
            ("Increase Font Size", "⌘="), ("Decrease Font Size", "⌘-"), ("Actual Size", "⌘0"),
        ]),
        ("Panels", [
            ("Toggle Sidebar", "⌘B"), ("Toggle File Explorer", "⇧⌘E"),
            ("Toggle Changes Panel", "⌥⌘G"), ("Toggle Composer", "⌘I"), ("Settings", "⌘,"),
        ]),
    ]

    var body: some View {
        ForEach(Self.groups, id: \.0) { group in
            Text(group.0).font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 18).padding(.bottom, 8)
            Rectangle().fill(p.border).frame(height: 1)
            ForEach(group.1, id: \.0) { item in
                HStack {
                    Text(item.0).font(.system(size: 14)).foregroundStyle(p.text)
                    Spacer()
                    Text(item.1).font(.system(size: 13).monospaced()).foregroundStyle(p.dim)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(p.selected).clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .padding(.vertical, 11)
                Rectangle().fill(p.border).frame(height: 1)
            }
        }
        Text("These shortcuts are fixed. The Quick Terminal shortcut is set on its own page.")
            .font(.system(size: 13)).foregroundStyle(p.dim).padding(.top, 18)
    }
}

// MARK: Server

@MainActor
final class ServerStatusModel: ObservableObject {
    @Published private(set) var sessions: [SessionInfo]?
    @Published private(set) var access: AccessReport?
    @Published private(set) var loaded = false

    func refresh() async {
        let path = TerminalServerLocation.socketPath
        let result = await Task.detached { (TerminalControl.sessions(socketPath: path), TerminalControl.accessReport(socketPath: path)) }.value
        sessions = result.0
        access = result.1
        loaded = true
    }
}

struct ServerPage: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @StateObject private var model = ServerStatusModel()

    var body: some View {
        Group {
            Text("Status").font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 18).padding(.bottom, 8)
            Rectangle().fill(p.border).frame(height: 1)
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Circle().fill(model.sessions != nil ? p.success : p.danger).frame(width: 8, height: 8)
                        Text(!model.loaded ? "Checking…" : model.sessions != nil ? "Running" : "Not running")
                            .font(.system(size: 14)).foregroundStyle(p.text)
                    }
                    Text("Terminals live in a background server, so they keep running when you quit the app. It stops by itself 30 seconds after the last terminal ends.")
                        .font(.system(size: 12.5)).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
                SmallButton(title: "Stop Server…") {
                    workspace.stopTerminalServer()
                    Task { try? await Task.sleep(nanoseconds: 800_000_000); await model.refresh() }
                }
            }
            .padding(.vertical, 18)
            Rectangle().fill(p.border).frame(height: 1)

            accessSection

            Text("Terminals (\(model.sessions?.count ?? 0))")
                .font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 18).padding(.bottom, 8)
            Rectangle().fill(p.border).frame(height: 1)
            if let sessions = model.sessions, !sessions.isEmpty {
                ForEach(sessions, id: \.id) { session in
                    HStack(spacing: 12) {
                        Image(systemName: "terminal").font(.system(size: 13)).foregroundStyle(p.dim)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(workspace.paneLabel(session.id) ?? "Not in an open tab")
                                .font(.system(size: 14)).foregroundStyle(p.text)
                            Text((session.cwd as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 12)).foregroundStyle(p.dim)
                        }
                        Spacer()
                        Text("pid \(session.pid)").font(.system(size: 12).monospaced()).foregroundStyle(p.faint)
                    }
                    .padding(.vertical, 12)
                    Rectangle().fill(p.border).frame(height: 1)
                }
            } else {
                Text(model.sessions == nil ? "The server is not running." : "No terminals are running.")
                    .font(.system(size: 13)).foregroundStyle(p.dim).padding(.vertical, 18)
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

extension ServerPage {
    @ViewBuilder
    var accessSection: some View {
        Text("File access").font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 18).padding(.bottom, 8)
        Rectangle().fill(p.border).frame(height: 1)
        if let access = model.access {
            HStack(spacing: 18) {
                ForEach([("Documents", access.documents), ("Desktop", access.desktop), ("Downloads", access.downloads)], id: \.0) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.1 ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(item.1 ? p.success : p.danger)
                        Text(item.0).font(.system(size: 13)).foregroundStyle(p.text)
                    }
                }
                Spacer()
            }
            .padding(.top, 14)
            if access.allGranted {
                Text("Terminals can read these folders.").font(.system(size: 12.5)).foregroundStyle(p.dim).padding(.vertical, 10)
            } else {
                Text(AccessHelp.explanation).font(.system(size: 12.5)).foregroundStyle(p.dim)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                HStack(spacing: 8) {
                    SmallButton(title: "Open Privacy Settings") { AccessHelp.openPrivacySettings() }
                    SmallButton(title: "Show Server in Finder") { AccessHelp.revealServer() }
                }
                .padding(.vertical, 12)
            }
        } else {
            Text("Start a terminal to check file access.").font(.system(size: 12.5)).foregroundStyle(p.dim).padding(.vertical, 14)
        }
        Rectangle().fill(p.border).frame(height: 1)
    }
}

/// Terminals run in the background server, so macOS asks for folder access for the server itself.
@MainActor
enum AccessHelp {
    static let explanation = "macOS lets a program read Documents, Desktop and Downloads only after you allow it, and the terminal server is its own program. Add it under Privacy & Security → Full Disk Access (drag it from Finder into the list, or use +), then choose Stop Server and open a new terminal."

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func revealServer() {
        if let url = TerminalServerLocation.executable { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Once per launch at most, and never again after "Don't remind me": explains why a terminal
    /// says "Operation not permitted" when the server lacks folder access.
    static func showHintIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: "hideFileAccessHint"), Bundle.main.bundleURL.pathExtension == "app" else { return }
        DispatchQueue.global().async {
            guard let report = TerminalControl.accessReport(socketPath: TerminalServerLocation.socketPath), !report.allGranted else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = "Terminals can't read some folders"
                    alert.informativeText = "Commands in Documents, Desktop or Downloads will say “Operation not permitted”.\n\n" + explanation
                    alert.addButton(withTitle: "Open Privacy Settings")
                    alert.addButton(withTitle: "Show Server in Finder")
                    alert.addButton(withTitle: "Later")
                    alert.showsSuppressionButton = true
                    alert.suppressionButton?.title = "Don't remind me"
                    let response = alert.runModal()
                    if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: "hideFileAccessHint") }
                    if response == .alertFirstButtonReturn { openPrivacySettings() }
                    if response == .alertSecondButtonReturn { revealServer() }
                }
            }
        }
    }
}

// MARK: Backup and restore

@MainActor
enum BackupActions {
    static func exportSettings(_ workspace: Workspace) {
        SettingsStore.save(workspace.settings)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "settings.toml"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? FileManager.default.removeItem(at: url)
        do { try FileManager.default.copyItem(at: SettingsStore.url, to: url) } catch { NSAlert(error: error).runModal() }
    }

    static func importSettings(_ workspace: Workspace) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .data]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        guard confirm("Replace your settings?", "Your current settings will be replaced by the ones in “\(url.lastPathComponent)”.", "Import") else { return }
        workspace.settings = AppSettings(toml: text)
    }

    static func resetSettings(_ workspace: Workspace) {
        guard confirm("Reset all settings?", "Every setting goes back to its default. Themes, projects and open terminals are not touched.", "Reset") else { return }
        workspace.settings = AppSettings()
    }

    static func revealSettings(_ workspace: Workspace) {
        if !FileManager.default.fileExists(atPath: SettingsStore.url.path) { SettingsStore.save(workspace.settings) }
        NSWorkspace.shared.activateFileViewerSelecting([SettingsStore.url])
    }

    static func openThemes() {
        try? FileManager.default.createDirectory(at: ThemeLibrary.userDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ThemeLibrary.userDirectory)
    }

    private static func confirm(_ title: String, _ message: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: Licenses

/// Panely's own license and the notices of the code it includes, read from the app bundle.
struct LicensesPage: View {
    @Environment(\.palette) private var p

    private struct Section: Identifiable {
        let id: Int
        let title: String
        let paragraphs: [String]
        let code: String?
    }

    private static func resource(_ name: String, _ ext: String?) -> String? {
        Bundle.main.url(forResource: name, withExtension: ext).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Splits the notices file at its `## ` headings; the text before the code block is prose, the block is the license.
    private static func sections(from markdown: String) -> [Section] {
        markdown.components(separatedBy: "\n## ").dropFirst().enumerated().map { index, chunk in
            let lines = chunk.components(separatedBy: "\n")
            let body = lines.dropFirst().joined(separator: "\n")
            let parts = body.components(separatedBy: "```")
            let prose = parts[0].components(separatedBy: "\n\n")
                .map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let code = parts.count > 1 ? parts[1].trimmingCharacters(in: .newlines) : nil
            return Section(id: index, title: lines[0], paragraphs: prose, code: code)
        }
    }

    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        VStack(alignment: .leading, spacing: 22) {
            Text("Panely\(version.map { " \($0)" } ?? "") is free software under the MIT License. It includes the open-source code listed below.")
                .font(.system(size: 13)).foregroundStyle(p.dim)
            if let license = Self.resource("LICENSE", nil) {
                block(title: "Panely", paragraphs: [], code: license.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if let notices = Self.resource("THIRD_PARTY_NOTICES", "md") {
                ForEach(Self.sections(from: notices)) { section in
                    block(title: section.title, paragraphs: section.paragraphs, code: section.code)
                }
            } else {
                Text("The license texts are only included in the built app. See LICENSE and THIRD_PARTY_NOTICES.md in the source.")
                    .font(.system(size: 13)).foregroundStyle(p.dim)
            }
        }
        .padding(.top, 8)
    }

    private func block(title: String, paragraphs: [String], code: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.text)
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, text in
                Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
                    .font(.system(size: 13)).foregroundStyle(p.dim).tint(p.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let code {
                Text(code)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.dim)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.selected)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
