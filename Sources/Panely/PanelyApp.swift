import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Set while a Quick Terminal shortcut is active, so closing the last window does not quit.
    static var keepAlive = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Self.keepAlive }
}

struct SettingsCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Settings…") { openWindow(id: "settings") }.keyboardShortcut(",")
    }
}

struct ThemeSettingsCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Choose Theme in Settings…") { openWindow(id: "settings") }
    }
}

@main
struct PanelyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        WindowGroup {
            ContentView(workspace: workspace)
                .background(WindowBackdrop(
                    transparency: workspace.settings.windowTransparency, effect: workspace.settings.windowEffect,
                    isDark: workspace.theme.isDark
                ))
                .environment(\.palette, workspace.palette)
                .frame(minWidth: 700, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
        Window("Settings", id: "settings") {
            SettingsView(workspace: workspace)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 680)
        .commands {
            CommandGroup(replacing: .appSettings) { SettingsCommand() }
            CommandGroup(after: .appInfo) {
                Button("Stop Terminal Server…") { workspace.stopTerminalServer() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { workspace.newTab() }.keyboardShortcut("t")
                Button("Add Project…") { workspace.addProject() }.keyboardShortcut("o")
                Button("Split Right") { workspace.split(.horizontal) }.keyboardShortcut("d")
                Button("Split Down") { workspace.split(.vertical) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Close Pane") { workspace.closeFocusedPane() }.keyboardShortcut("w")
                Button("Close Tab") { workspace.closeSelectedTab() }.keyboardShortcut("w", modifiers: [.command, .shift])
            }
            CommandMenu("Terminal") {
                Button("Find…") { workspace.find(.showFindPanel) }.keyboardShortcut("f")
                Button("Find Next") { workspace.find(.next) }.keyboardShortcut("g")
                Button("Find Previous") { workspace.find(.previous) }.keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Button("Increase Font Size") { workspace.adjustFontSize(1) }.keyboardShortcut("=")
                Button("Decrease Font Size") { workspace.adjustFontSize(-1) }.keyboardShortcut("-")
                Button("Actual Size") { workspace.adjustFontSize(nil) }.keyboardShortcut("0")
                Divider()
                Button("Command Palette…") { workspace.showPalette.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            }
            CommandMenu("Composer") {
                Button("Toggle Composer") { workspace.toggleComposer() }.keyboardShortcut("i")
            }
            CommandMenu("Git") {
                Button("Toggle Changes Panel") { workspace.gitModel.showChanges.toggle() }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                Button("Refresh Status") { workspace.gitModel.refresh() }
            }
            CommandMenu("Theme") {
                Text("Current: \(workspace.theme.name)")
                ThemeSettingsCommand()
                Divider()
                Button("Reload Themes") { workspace.reloadThemes() }
                Button("Open Themes Folder") {
                    try? FileManager.default.createDirectory(at: ThemeLibrary.userDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(ThemeLibrary.userDirectory)
                }
            }
            CommandGroup(after: .sidebar) {
                Button("Toggle Sidebar") { workspace.showSidebar.toggle() }.keyboardShortcut("b")
                Button("Toggle File Explorer") { workspace.explorer.isOpen.toggle() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Next Tab") { workspace.cycleTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Tab") { workspace.cycleTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            }
        }
    }
}
