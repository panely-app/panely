import AppKit
import PanelyCore
import SwiftUI

private struct SettingItem: Identifiable {
    let id: String
    let section: String
    let title: String
    let description: String
    let control: AnyView
}

struct SettingsView: View {
    @ObservedObject var workspace: Workspace
    @State private var category = "General"
    @State private var search = ""

    private static let categories = [
        "General", "Appearance", "Terminal", "Quick Terminal", "Composer", "Keyboard", "Server", "Backup & Restore", "Licenses",
    ]

    private var p: Palette { Palette(workspace.theme) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(p.border).frame(width: 1)
            detail
        }
        .frame(minWidth: 820, minHeight: 520)
        .background(p.background)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.palette, p)
        .preferredColorScheme(workspace.theme.isDark ? .dark : .light)
    }

    // MARK: Left column

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            WindowDragArea().frame(height: 38)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(p.dim)
                TextField("Search settings...", text: $search)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(p.background.opacity(0.7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 8).padding(.bottom, 12)

            ForEach(Self.categories, id: \.self) { name in
                Button { category = name; search = "" } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(p.dim)
                        Text(name).font(.system(size: 13)).foregroundStyle(p.text)
                        Spacer()
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(category == name && search.isEmpty ? p.selected : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8).padding(.vertical, 1)
            }
            Spacer()
        }
        .frame(width: 240)
        .background(p.sidebar)
    }

    // MARK: Right column

    private var detail: some View {
        VStack(spacing: 0) {
            HStack {
                Text("User").font(.system(size: 12)).foregroundStyle(p.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(p.accent.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 6))
                Spacer()
                Button("Edit in settings.toml") { SettingsStore.openInEditor(workspace.settings) }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(p.text)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(p.selected).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 14)
            .background(WindowDragArea())

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    page
                }
                .padding(.horizontal, 28).padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static let autoSaveNote = "Changes apply immediately. Press Return or leave a field to save text."

    @ViewBuilder
    private var page: some View {
        if !search.isEmpty {
            title("Search results")
            rows(for: (generalItems + appearanceItems + terminalItems + quickTerminalItems + composerItems).filter(matchesSearch))
        } else {
            title(category)
            switch category {
            case "General": rows(for: generalItems)
            case "Appearance": rows(for: appearanceItems)
            case "Terminal": rows(for: terminalItems)
            case "Quick Terminal": rows(for: quickTerminalItems)
            case "Composer": rows(for: composerItems)
            case "Keyboard": KeyboardPage()
            case "Server": ServerPage(workspace: workspace)
            case "Backup & Restore": rows(for: backupItems)
            case "Licenses": LicensesPage()
            default: EmptyView()
            }
            if ["General", "Appearance", "Terminal", "Quick Terminal", "Composer"].contains(category) {
                Text(Self.autoSaveNote).font(.system(size: 13)).foregroundStyle(p.dim).padding(.top, 18)
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 22)).foregroundStyle(p.text).padding(.bottom, 6)
    }

    private func matchesSearch(_ item: SettingItem) -> Bool {
        item.title.localizedCaseInsensitiveContains(search) || item.description.localizedCaseInsensitiveContains(search)
    }

    @ViewBuilder
    private func rows(for items: [SettingItem]) -> some View {
        let sections = items.reduce(into: [String]()) { if !$0.contains($1.section) { $0.append($1.section) } }
        ForEach(sections, id: \.self) { section in
            Text(section).font(.system(size: 12)).foregroundStyle(p.dim).padding(.top, 18).padding(.bottom, 8)
            Rectangle().fill(p.border).frame(height: 1)
            ForEach(items.filter { $0.section == section }) { item in
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.system(size: 14)).foregroundStyle(p.text)
                        Text(item.description).font(.system(size: 12.5)).foregroundStyle(p.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 20)
                    item.control
                }
                .padding(.vertical, 18)
                Rectangle().fill(p.border).frame(height: 1)
            }
        }
    }

    // MARK: General items

    private var generalItems: [SettingItem] {
        let s = $workspace.settings
        return [
            SettingItem(
                id: "restore", section: "Startup", title: "Restore tabs on launch",
                description: "Reopen your tabs, splits and folders when the app starts.",
                control: AnyView(SwitchToggle(isOn: s.restoreSession))
            ),
            SettingItem(
                id: "keeprunning", section: "Startup", title: "Keep terminals running after quit",
                description: "Shells and the programs in them keep running in the background when you quit, and are there again when you reopen the app. Turn off to end them on quit.",
                control: AnyView(SwitchToggle(isOn: s.keepTerminalsRunning))
            ),
            SettingItem(
                id: "shell", section: "Terminals", title: "Default shell",
                description: "The shell new terminals start. System default uses $SHELL. Terminals that are already running keep theirs.",
                control: AnyView(ShellPicker(selection: s.shell))
            ),
            SettingItem(
                id: "notify", section: "Alerts", title: "Notifications",
                description: "Notify when a command that ran for 10 seconds or more finishes, or a terminal rings its bell, while you are in another tab or app.",
                control: AnyView(SwitchToggle(isOn: s.notificationsEnabled))
            ),
        ]
    }

    // MARK: Backup items

    private var backupItems: [SettingItem] {
        [
            SettingItem(
                id: "bk-export", section: "Settings", title: "Export settings",
                description: "Save a copy of settings.toml, for a backup or another Mac.",
                control: AnyView(SmallButton(title: "Export…") { BackupActions.exportSettings(workspace) })
            ),
            SettingItem(
                id: "bk-import", section: "Settings", title: "Import settings",
                description: "Replace your settings with a settings.toml you exported earlier.",
                control: AnyView(SmallButton(title: "Import…") { BackupActions.importSettings(workspace) })
            ),
            SettingItem(
                id: "bk-reset", section: "Settings", title: "Reset settings",
                description: "Go back to the default settings. Themes, projects and open terminals are not touched.",
                control: AnyView(SmallButton(title: "Reset…") { BackupActions.resetSettings(workspace) })
            ),
            SettingItem(
                id: "bk-reveal", section: "Files", title: "Settings folder",
                description: "Show settings.toml and the saved tabs in Finder.",
                control: AnyView(SmallButton(title: "Show in Finder") { BackupActions.revealSettings(workspace) })
            ),
            SettingItem(
                id: "bk-themes", section: "Files", title: "Themes folder",
                description: "Put your own theme files here (Ghostty format), then choose Reload Themes in the Theme menu.",
                control: AnyView(SmallButton(title: "Open Folder") { BackupActions.openThemes() })
            ),
        ]
    }

    // MARK: Composer items

    private var composerItems: [SettingItem] {
        let s = $workspace.settings
        return [
            SettingItem(
                id: "cmp-clear-send", section: "Behavior", title: "Clear after sending",
                description: "Empty the draft once it has been sent. If only a selection was sent, just that part is removed.",
                control: AnyView(SwitchToggle(isOn: s.composerClearAfterSending))
            ),
            SettingItem(
                id: "cmp-clear-close", section: "Behavior", title: "Clear on close",
                description: "Discard the draft when closing Composer or switching projects.",
                control: AnyView(SwitchToggle(isOn: s.composerClearOnClose))
            ),
            SettingItem(
                id: "cmp-font", section: "Text", title: "Composer font",
                description: "Font family used for composing text.",
                control: AnyView(FontPicker(selection: s.composerFont))
            ),
            SettingItem(
                id: "cmp-line", section: "Text", title: "Composer line height",
                description: "Line spacing from \(AppSettings.composerLineHeightRange.lowerBound) to \(AppSettings.composerLineHeightRange.upperBound).",
                control: AnyView(DecimalField(value: s.composerLineHeight))
            ),
        ]
    }

    // MARK: Quick Terminal items

    private var quickTerminalItems: [SettingItem] {
        let s = $workspace.settings
        let size = AppSettings.quickTerminalDefaultSize
        return [
            SettingItem(
                id: "qt-enabled", section: "General", title: "Enable Quick Terminal",
                description: "Show a persistent home-directory shell with a shortcut.",
                control: AnyView(SwitchToggle(isOn: s.quickTerminalEnabled))
            ),
            SettingItem(
                id: "qt-shortcut", section: "Shortcut", title: "Open Quick Terminal",
                description: "Record a system-wide shortcut to open Quick Terminal.",
                control: AnyView(ShortcutRecorder(shortcut: s.quickTerminalShortcut, controller: workspace.quickTerminal))
            ),
            SettingItem(
                id: "qt-size", section: "Size", title: "Terminal size",
                description: "Width \(AppSettings.quickTerminalWidthRange.lowerBound)–\(AppSettings.quickTerminalWidthRange.upperBound); height \(AppSettings.quickTerminalHeightRange.lowerBound)–\(AppSettings.quickTerminalHeightRange.upperBound) pixels.",
                control: AnyView(HStack(spacing: 8) {
                    Text("Width").font(.system(size: 13)).foregroundStyle(p.text)
                    NumberField(value: s.quickTerminalWidth, width: 72)
                    Text("Height").font(.system(size: 13)).foregroundStyle(p.text)
                    NumberField(value: s.quickTerminalHeight, width: 72)
                    SmallButton(title: "Reset") {
                        workspace.settings.quickTerminalWidth = size.width
                        workspace.settings.quickTerminalHeight = size.height
                    }
                })
            ),
            SettingItem(
                id: "qt-transparency", section: "Appearance", title: "Terminal transparency",
                description: "Transparency of the terminal background.",
                control: AnyView(PercentSlider(value: s.quickTerminalTransparency))
            ),
            SettingItem(
                id: "qt-vibrancy", section: "Appearance", title: "Background vibrancy",
                description: "Vibrancy of the glass background.",
                control: AnyView(HStack(spacing: 8) {
                    PercentSlider(value: s.quickTerminalVibrancy)
                    SmallButton(title: "Reset") { workspace.settings.quickTerminalVibrancy = 50 }
                })
            ),
        ]
    }

    // MARK: Terminal items

    private var terminalItems: [SettingItem] {
        let s = $workspace.settings
        return [
            SettingItem(
                id: "font", section: "Text", title: "Font family",
                description: "The typeface used to render text in every terminal pane.",
                control: AnyView(FontPicker(selection: s.fontFamily))
            ),
            SettingItem(
                id: "fontsize", section: "Text", title: "Font size (points)",
                description: "Default terminal text size.",
                control: AnyView(NumberField(value: s.fontSize))
            ),
            SettingItem(
                id: "copyselect", section: "Behavior", title: "Copy on select",
                description: "Copy selected terminal text to the clipboard as soon as you finish selecting.",
                control: AnyView(SwitchToggle(isOn: s.copyOnSelect))
            ),
            SettingItem(
                id: "newpane", section: "Behavior", title: "New pane directory",
                description: "Start new splits in the project folder or the current pane's working directory.",
                control: AnyView(SegmentedChoice(
                    options: [(NewPaneDirectory.project, "Project"), (.currentPane, "Current pane")],
                    selection: s.newPaneDirectory
                ))
            ),
        ]
    }

    // MARK: Appearance items

    private var appearanceItems: [SettingItem] {
        let s = $workspace.settings
        return [
            SettingItem(
                id: "light", section: "Themes", title: "Light theme",
                description: "Colors for the interface and terminals when macOS uses light appearance.",
                control: AnyView(ThemePicker(themes: workspace.themes, selection: s.lightTheme))
            ),
            SettingItem(
                id: "dark", section: "Themes", title: "Dark theme",
                description: "Colors for the interface and terminals when macOS uses dark appearance.",
                control: AnyView(ThemePicker(themes: workspace.themes, selection: s.darkTheme))
            ),
            SettingItem(
                id: "expand", section: "Interface", title: "Expand sidebar",
                description: "Show project names alongside their icons in the workspace sidebar.",
                control: AnyView(SwitchToggle(isOn: s.expandSidebar))
            ),
            SettingItem(
                id: "status", section: "Interface", title: "Show status bar",
                description: "Show the folder, git branch and changes at the bottom of the workspace.",
                control: AnyView(SwitchToggle(isOn: s.showStatusBar))
            ),
            SettingItem(
                id: "collapsed", section: "Interface", title: "Collapsed sidebar style",
                description: "Show project icons or hide the sidebar completely when it is collapsed.",
                control: AnyView(SegmentedChoice(
                    options: [(CollapsedSidebarStyle.icons, "Icons"), (.hidden, "Hidden")],
                    selection: s.collapsedSidebarStyle
                ))
            ),
            SettingItem(
                id: "win-transparency", section: "Interface", title: "Window transparency",
                description: "How see-through the whole window is. 0 keeps it solid.",
                control: AnyView(HStack(spacing: 8) {
                    PercentSlider(value: s.windowTransparency)
                    SmallButton(title: "Reset") { workspace.settings.windowTransparency = 0 }
                })
            ),
            SettingItem(
                id: "win-effect", section: "Interface", title: "Window effect",
                description: "What shows through a transparent window: the desktop, a blurred desktop, or Liquid Glass (macOS 26).",
                control: AnyView(SegmentedChoice(
                    options: windowEffectOptions, selection: s.windowEffect
                ))
            ),
            SettingItem(
                id: "vibrancy", section: "Interface", title: "Sidebar vibrancy",
                description: "Use a translucent macOS background while the sidebar is expanded.",
                control: AnyView(SwitchToggle(isOn: s.sidebarVibrancy))
            ),
            SettingItem(
                id: "level", section: "Interface", title: "Sidebar vibrancy level",
                description: "How much of the macOS background effect shows through the theme color, from 0 to 100. Collapsed sidebars stay solid.",
                control: AnyView(NumberField(value: s.sidebarVibrancyLevel))
            ),
        ]
    }
}

// MARK: Controls

struct SwitchToggle: View {
    @Environment(\.palette) private var p
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(p.accent)
    }
}

struct SegmentedChoice<Value: Hashable>: View {
    @Environment(\.palette) private var p
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button { selection = option.0 } label: {
                    Text(option.1).font(.system(size: 12))
                        .foregroundStyle(selection == option.0 ? p.accentForeground : p.text)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(selection == option.0 ? p.accent : .clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(p.selected)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

struct NumberField: View {
    @Environment(\.palette) private var p
    @Binding var value: Int
    var width: CGFloat = 200
    var body: some View {
        TextField("", value: $value, format: .number)
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
            .padding(.horizontal, 10).frame(width: width, height: 28)
            .background(p.selected)
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct ThemeSwatches: View {
    let theme: ThemeDefinition
    var body: some View {
        HStack(spacing: -3) {
            ForEach(Array(theme.ansi.enumerated()), id: \.offset) { _, c in
                Circle().fill(Color(hex: c.hex)).frame(width: 11, height: 11)
            }
        }
    }
}

/// A button showing the current value; opens a searchable popover list.
struct SearchPicker<Accessory: View>: View {
    @Environment(\.palette) private var p
    let items: [String]
    @Binding var selection: String
    let placeholder: String
    @ViewBuilder let accessory: (String) -> Accessory
    @State private var open = false
    @State private var query = ""

    private var filtered: [String] {
        query.isEmpty ? items : items.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack {
                Text(selection).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(p.dim)
            }
            .padding(.horizontal, 10).frame(width: 260, height: 30)
            .background(p.selected)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
                    .padding(10)
                Rectangle().fill(p.border).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered, id: \.self) { item in
                                Button {
                                    selection = item
                                    open = false
                                } label: {
                                    HStack {
                                        Text(item).font(.system(size: 13)).foregroundStyle(p.text).lineLimit(1)
                                        Spacer()
                                        accessory(item)
                                    }
                                    .padding(.horizontal, 10).frame(height: 30)
                                    .background(item == selection ? p.selected : .clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(item)
                            }
                        }
                    }
                    .frame(height: 300)
                    .onAppear { proxy.scrollTo(selection, anchor: .center) }
                }
            }
            .frame(width: 320)
            .background(p.sidebar)
            .environment(\.palette, p)
        }
        .onChange(of: open) { _, isOpen in if isOpen { query = "" } }
    }
}

struct ThemePicker: View {
    let themes: [ThemeDefinition]
    @Binding var selection: String

    var body: some View {
        SearchPicker(items: themes.map(\.name), selection: $selection, placeholder: "Change Theme...") { name in
            if let theme = themes.first(where: { $0.name == name }) { ThemeSwatches(theme: theme) }
        }
    }
}

struct FontPicker: View {
    @Binding var selection: String
    private static let families = NSFontManager.shared.availableFontFamilies

    var body: some View {
        SearchPicker(items: Self.families, selection: $selection, placeholder: "Search fonts...") { _ in EmptyView() }
    }
}

struct SmallButton: View {
    @Environment(\.palette) private var p
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12)).foregroundStyle(p.text)
                .padding(.horizontal, 12).frame(height: 28)
                .background(p.selected)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

struct PercentSlider: View {
    @Environment(\.palette) private var p
    @Binding var value: Int
    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }), in: 0...100)
                .tint(p.accent).frame(width: 220)
            Text("\(value)%").font(.system(size: 13).monospacedDigit()).foregroundStyle(p.dim)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// Records a system-wide shortcut: press the keys while recording; Esc cancels.
struct ShortcutRecorder: View {
    @Environment(\.palette) private var p
    @Binding var shortcut: KeyShortcut?
    @ObservedObject var controller: QuickTerminalController
    @State private var recording = false
    @State private var hint: String?
    @State private var monitor: Any?

    private var status: String {
        if let error = controller.shortcutError { return error }
        if let hint { return hint }
        if recording { return "Press the new shortcut…" }
        return shortcut == nil ? "No shortcut assigned" : "Works from any app"
    }

    private var statusIsProblem: Bool { controller.shortcutError != nil || hint != nil }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 8) {
                Text(shortcut.map(ShortcutLabel.text) ?? "No Shortcut")
                    .font(.system(size: 12)).foregroundStyle(p.text)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(p.selected)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(recording ? p.accent : .clear, lineWidth: 1.5))
                SmallButton(title: recording ? "Cancel" : "Record Shortcut…") { recording ? stop() : start() }
                if shortcut != nil && !recording { SmallButton(title: "Clear") { shortcut = nil } }
            }
            Text(status).font(.system(size: 12))
                .foregroundStyle(statusIsProblem ? Color(hex: 0xF0883E) : p.dim)
                .multilineTextAlignment(.trailing).frame(maxWidth: 320, alignment: .trailing)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        hint = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 && flags.isEmpty { stop(); return nil }
            let candidate = KeyShortcut(
                keyCode: Int(event.keyCode), command: flags.contains(.command), option: flags.contains(.option),
                control: flags.contains(.control), shift: flags.contains(.shift)
            )
            if candidate.hasRequiredModifier {
                shortcut = candidate
                stop()
            } else {
                hint = "Include ⌘, ⌥ or ⌃ so it does not interfere with typing."
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct DecimalField: View {
    @Environment(\.palette) private var p
    @Binding var value: Double
    var body: some View {
        TextField("", value: $value, format: .number.precision(.fractionLength(0...1)))
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(p.text)
            .padding(.horizontal, 10).frame(width: 200, height: 28)
            .background(p.selected)
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private var windowEffectOptions: [(WindowEffect, String)] {
    var options: [(WindowEffect, String)] = [(.none, "None"), (.blur, "Blur")]
    if #available(macOS 26.0, *) { options.append((.glass, "Glass")) }
    return options
}
