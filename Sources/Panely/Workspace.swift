import AppKit
import Foundation
import PanelyCore
import SwiftTerm
import UserNotifications

final class PaneTerminalView: LocalProcessTerminalView {
    /// Dragging inside the terminal must select text, not move the window.
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu() }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        TerminalLink.open(link, roots: (process.shellPid > 0 ? ProcessDirectory.of(pid: process.shellPid) : nil).map { [$0] } ?? [])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes(Self.dropTypes)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(for: sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(for: sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { insertDropped(sender) }
}

extension HexColor {
    var termColor: SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16(r) * 257, green: UInt16(g) * 257, blue: UInt16(b) * 257)
    }
}

enum TabColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, pink, gray
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var hex: UInt32 {
        switch self {
        case .red: return 0xF25F5C
        case .orange: return 0xF2994A
        case .yellow: return 0xE8C547
        case .green: return 0x4CC38A
        case .blue: return 0x4A8CF0
        case .purple: return 0x9C7BEA
        case .pink: return 0xEC6FAE
        case .gray: return 0x8D869A
        }
    }
}

struct Tab: Identifiable {
    let id = UUID()
    /// Set by the shell's title escape sequences.
    var title = ""
    /// Set by "Rename Tab"; wins over `title`.
    var customTitle: String?
    var color: TabColor?
    var isPinned = false
    /// A background tab finished a command or rang the bell; cleared when you look at it.
    var needsAttention = false
    var root: SplitNode
    var focused: UUID
    var cwd: String
    /// Set for a tab opened to edit a file; it is not part of the saved session.
    var editorPath: String?
    var hasUnsavedChanges = false

    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if let editorPath { return (editorPath as NSString).lastPathComponent }
        return title.isEmpty ? (cwd as NSString).lastPathComponent : title
    }
}

struct Project: Identifiable {
    static let homeID = UUID()
    let id: UUID
    var name: String
    /// A folder on this Mac, or on `host` when that is set.
    var path: String
    /// ssh host for a project that lives on a server; nil for a local one.
    var host: String?
    var tabs: [Tab] = []
    var selectedTab: UUID?
    /// Chosen in the sidebar; nil keeps the automatic look (a letter on a color picked from the name).
    var icon: String?
    var color: TabColor?
    var isHome: Bool { id == Project.homeID }
    var isRemote: Bool { host != nil }
    /// Identifies the project in the saved session; a remote path must not collide with a local one.
    var key: String { host.map { "ssh://\($0)\(path)" } ?? path }
}

private struct StoredProject: Codable {
    var name: String
    var path: String
    var host: String?
    var icon: String?
    var color: String?
}

@MainActor
final class Workspace: NSObject, ObservableObject, RemoteTerminalDelegate, UNUserNotificationCenterDelegate {
    @Published var projects: [Project] = [] { didSet { scheduleSessionSave() } }
    /// The named groups the sidebar sorts projects into; saved on every change.
    @Published var grouping = ProjectGrouping() { didSet { saveGrouping() } }
    /// Edited deploy commands by `Project.key`; a project without an entry offers `DeployCommand.defaults`.
    @Published var deployCommandsByProject: [String: [DeployCommand]] = [:] { didSet { saveDeployCommands() } }
    @Published var selectedProject: UUID = Project.homeID { didSet { scheduleSessionSave() } }
    let gitModel = GitModel()
    let explorer = FileExplorerModel()
    let agentUsage = AgentUsageModel()
    let subagents = SubagentModel()
    let tabAgents = TabAgentModel()
    /// Tabs with a program running that is producing output right now; the sidebar shows a spinner for them.
    @Published private(set) var workingTabs: Set<UUID> = []
    let quickTerminal = QuickTerminalController()
    let composer = ComposerModel()
    @Published var showAddProject = false
    @Published var showPalette = false
    private var busySince: [UUID: Date] = [:]
    /// Since when a terminal has been out of sight, to release the views of forgotten idle tabs.
    private var hiddenSince: [UUID: Date] = [:]
    private var busyCommand: [UUID: String] = [:]
    @Published var themes: [ThemeDefinition] = ThemeLibrary.all()
    @Published var settings: AppSettings = SettingsStore.load() {
        didSet {
            guard settings != oldValue else { return }
            SettingsStore.save(settings)
            applyThemeToAll()
            if settings.restoreSession && !oldValue.restoreSession { scheduleSessionSave() }
        }
    }
    @Published var systemDark = Workspace.detectSystemDark() { didSet { applyThemeToAll() } }
    private var terminals: [UUID: RemoteTerminalView] = [:]
    private var editors: [UUID: EditorController] = [:]
    private var paneStartDirectory: [UUID: String] = [:]
    /// A command a new server tab runs on the server before it hands over to the shell (see `runDeploy`).
    private var paneRunCommand: [UUID: String] = [:]
    /// Last known folder of each pane's shell; the source for saving panes that have no live terminal.
    private var knownDirectories: [UUID: String] = [:]
    private var sessionReady = false
    private var sessionSaveWork: DispatchWorkItem?
    private static let defaultsKey = "projects"

    var theme: ThemeDefinition {
        let name = systemDark ? settings.darkTheme : settings.lightTheme
        return themes.first { $0.name == name } ?? (systemDark ? .panelyDark : .panelyLight)
    }

    var showSidebar: Bool {
        get { settings.expandSidebar }
        set { settings.expandSidebar = newValue }
    }

    private static func detectSystemDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    override init() {
        super.init()
        quickTerminal.apply(settings: settings, theme: theme)
        tabAgents.onChange = { [weak self] in self?.objectWillChange.send() }
        projects = [Project(id: Project.homeID, name: "Home", path: NSHomeDirectory())]
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode([StoredProject].self, from: data) {
            projects += stored.map {
                Project(id: UUID(), name: $0.name, path: $0.path, host: $0.host, icon: $0.icon, color: $0.color.flatMap(TabColor.init(rawValue:)))
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.groupingKey),
           let saved = try? JSONDecoder().decode(ProjectGrouping.self, from: data) {
            grouping = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.deployKey),
           let saved = try? JSONDecoder().decode([String: [DeployCommand]].self, from: data) {
            deployCommandsByProject = saved
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDark = Workspace.detectSystemDark() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let onDisk = SettingsStore.load()
                if onDisk != self.settings { self.settings = onDisk }
                self.reloadEditorsFromDisk()
            }
        }
        TerminalServerLocation.ensureRunning()
        let blocking = TerminalServerLocation.replaceOutdatedServerIfIdle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if let blocking { Workspace.offerServerRestart(terminals: blocking) } else { AccessHelp.showHintIfNeeded() }
        }
        if Notifier.available { UNUserNotificationCenter.current().delegate = self }
        TerminalLink.openInEditor = { [weak self] path, line, column in
            MainActor.assumeIsolated { self?.openFile(path, line: line, column: column) ?? false }
        }
        restoreSession()
        composer.switchProject(currentProject.path, discardCurrent: false)
        if currentProject.tabs.isEmpty { newTab() }
        endOrphanedSessions()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveSessionNow()
                if self?.settings.keepTerminalsRunning == false { self?.endAllSessions() }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDirectories()
                self?.refreshAgentUsage()
                self?.subagents.refresh()
                self?.refreshTabAgents()
                self?.trackCommands()
            }
        }
        sessionReady = true
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                if let t = Self.terminalView(under: event), let pane = self?.paneID(of: t) {
                    self?.setFocus(pane)
                } else {
                    // A click in an editor: once the click has moved the keyboard there, record that pane as focused.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { if let pane = self?.paneHoldingKeyboard() { self?.setFocus(pane) } }
                    }
                }
            }
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            MainActor.assumeIsolated {
                guard let t = Self.terminalView(under: event) else { return }
                // Let the view finish its own mouse-up handling before reading the selection.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self?.settings.copyOnSelect == true, t.selectionActive,
                              let text = t.getSelection(), !text.isEmpty else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            }
            return event
        }
    }

    private static func terminalView(under event: NSEvent) -> TerminalView? {
        var view = event.window?.contentView?.hitTest(event.locationInWindow)
        while let v = view {
            if let t = v as? TerminalView { return t }
            view = v.superview
        }
        return nil
    }

    // MARK: Session (tabs survive a restart; running programs do not)

    private func scheduleSessionSave() {
        guard sessionReady, settings.restoreSession else { return }
        sessionSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSessionNow() }
        }
        sessionSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func saveSessionNow() {
        guard sessionReady, settings.restoreSession else { return }
        sessionSaveWork?.cancel()
        refreshDirectories()
        SessionStore.save(sessionSnapshot())
    }

    private func sessionSnapshot() -> SessionSnapshot {
        SessionSnapshot(selectedProject: currentProject.key, projects: projects.map { project in
            ProjectSnapshot(
                path: project.key,
                selectedTab: project.tabs.filter { $0.editorPath == nil }.firstIndex { $0.id == project.selectedTab },
                tabs: project.tabs.filter { $0.editorPath == nil }.map { tab in
                    let (root, focused) = rootWithoutEditors(tab)
                    let directories = Dictionary(uniqueKeysWithValues: root.leafIDs.map {
                        ($0.uuidString, knownDirectories[$0] ?? tab.cwd)
                    })
                    return TabSnapshot(
                        title: tab.title, customTitle: tab.customTitle, color: tab.color?.rawValue,
                        isPinned: tab.isPinned, root: root, focused: focused,
                        cwd: directories[focused.uuidString] ?? tab.cwd, paneDirectories: directories
                    )
                }
            )
        })
    }

    private func restoreSession() {
        guard settings.restoreSession, let saved = SessionStore.load() else { return }
        let snapshot = saved.sanitized(directoryExists: {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue
        }, fallbackDirectory: NSHomeDirectory())
        for project in snapshot.projects {
            guard let p = projects.firstIndex(where: { $0.key == project.path }) else { continue }
            var tabs: [Tab] = []
            for item in project.tabs {
                var tab = Tab(root: item.root, focused: item.focused, cwd: item.cwd)
                tab.title = item.title
                tab.customTitle = item.customTitle
                tab.color = item.color.flatMap(TabColor.init(rawValue:))
                tab.isPinned = item.isPinned
                for (key, directory) in item.paneDirectories {
                    guard let id = UUID(uuidString: key) else { continue }
                    paneStartDirectory[id] = directory
                    knownDirectories[id] = directory
                }
                tabs.append(tab)
            }
            guard !tabs.isEmpty else { continue }
            projects[p].tabs = tabs
            projects[p].selectedTab = project.selectedTab.flatMap { tabs.indices.contains($0) ? tabs[$0].id : nil } ?? tabs[0].id
        }
        if let key = snapshot.selectedProject, let target = projects.first(where: { $0.key == key }) {
            selectedProject = target.id
        }
    }

    /// Reads each shell's real folder from the system, so `cd` is followed with or without shell integration.
    func refreshDirectories() {
        var currentChanged = false
        for (pane, view) in terminals {
            // The shell of a server project is ssh; its folder on this Mac says nothing about the server.
            if let (p, _) = location(of: pane), projects[p].isRemote { continue }
            guard view.shellPid > 0, case let pid = view.shellPid, let directory = ProcessDirectory.of(pid: pid) else { continue }
            knownDirectories[pane] = directory
            if let (p, _) = location(of: pane) { view.linkRoots.update(directory: directory, project: projects[p].path) }
            if let (p, t) = location(of: pane), projects[p].tabs[t].focused == pane, projects[p].tabs[t].cwd != directory {
                projects[p].tabs[t].cwd = directory
                if p == projectIndex && t == currentTabIndex { currentChanged = true }
            }
        }
        if currentChanged { refreshGit() }
    }

    /// Finds out which tabs have Claude or Codex running, to show their icon instead of the terminal's.
    private func refreshTabAgents() {
        var shells: [(tab: UUID, pids: [pid_t])] = []
        for project in projects where !project.isRemote {
            for tab in project.tabs where tab.editorPath == nil {
                let order = [tab.focused] + tab.root.leafIDs.filter { $0 != tab.focused }
                let pids = order.compactMap { terminals[$0]?.shellPid }.filter { $0 > 0 }
                if !pids.isEmpty { shells.append((tab.id, pids)) }
            }
        }
        tabAgents.update(shells: shells)
    }

    /// Looks for Claude or Codex in the focused pane and keeps its limits fresh.
    private func refreshAgentUsage() {
        let pid = currentTab.flatMap { terminals[$0.focused]?.shellPid }
        agentUsage.update(shellPid: pid)
    }

    // MARK: Notifications

    /// True when you are not looking at this pane: another app is in front or another tab is shown.
    private func isBackground(_ pane: UUID) -> Bool {
        guard NSApp.isActive, let (p, t) = location(of: pane) else { return true }
        return !(p == projectIndex && projects[p].tabs[t].id == currentProject.selectedTab)
    }

    private func notify(pane: UUID, title: String, body: String) {
        guard settings.notificationsEnabled, let (p, t) = location(of: pane) else { return }
        projects[p].tabs[t].needsAttention = true
        let tabName = projects[p].tabs[t].displayTitle
        Notifier.post(title: title, body: "\(body) — \(projects[p].name) · \(tabName)", pane: pane)
    }

    /// Watches what each shell is running; a command that ran for a while and ended while you were
    /// elsewhere sends a notification.
    private func trackCommands() {
        if NSApp.isActive, let t = currentTabIndex, currentProject.tabs[t].needsAttention {
            projects[projectIndex].tabs[t].needsAttention = false
        }
        let now = Date()
        for (pane, view) in terminals where view.shellPid > 0 {
            if let command = AgentProbe.foregroundCommand(under: view.shellPid) {
                busySince[pane] = busySince[pane] ?? now
                busyCommand[pane] = command
            } else if let since = busySince.removeValue(forKey: pane) {
                let command = busyCommand.removeValue(forKey: pane) ?? "Command"
                if now.timeIntervalSince(since) >= 10, isBackground(pane) {
                    notify(pane: pane, title: "\(command) finished", body: "Ran for \(Int(now.timeIntervalSince(since)))s")
                }
            }
        }
        var working: Set<UUID> = []
        for project in projects {
            for tab in project.tabs where tab.root.leafIDs.contains(where: { busySince[$0] != nil && terminals[$0]?.isStreaming == true }) {
                working.insert(tab.id)
            }
        }
        if working != workingTabs { workingTabs = working }
        releaseIdleTerminals(now)
    }

    /// A tab nobody has looked at for a while, with nothing running in it, gives back its terminal view (the Metal
    /// surfaces and scrollback it holds are most of the app's memory). Showing the tab again re-attaches to the session.
    private func releaseIdleTerminals(_ now: Date) {
        let visible = Set(currentTab?.root.leafIDs ?? [])
        for (pane, view) in Array(terminals) {
            if visible.contains(pane) { hiddenSince[pane] = nil; continue }
            let since = hiddenSince[pane] ?? now
            hiddenSince[pane] = since
            guard view.shellPid > 0, let (p, t) = location(of: pane) else { continue }
            let release = IdleTerminalPolicy.shouldRelease(
                hiddenFor: now.timeIntervalSince(since), hasForegroundProgram: busySince[pane] != nil,
                isStreaming: view.isStreaming, needsAttention: projects[p].tabs[t].needsAttention
            )
            if release {
                terminals.removeValue(forKey: pane)?.detach()
                hiddenSince[pane] = nil
            }
        }
    }

    /// Brings a pane's tab to the front, from a notification.
    func revealPane(_ pane: UUID) {
        guard let (p, t) = location(of: pane) else { return }
        selectedProject = projects[p].id
        projects[p].selectedTab = projects[p].tabs[t].id
        projects[p].tabs[t].needsAttention = false
        NSApp.activate(ignoringOtherApps: true)
        refreshGit()
        DispatchQueue.main.async { [weak self] in self?.focusTerminal(pane) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = (response.notification.request.content.userInfo["pane"] as? String).flatMap(UUID.init(uuidString:))
        DispatchQueue.main.async {
            MainActor.assumeIsolated { if let id { self.revealPane(id) } }
            completionHandler()
        }
    }

    // MARK: Find and font size

    func find(_ action: NSFindPanelAction) {
        if let pane = currentTab?.focused, let editor = editors[pane] { editor.find(); return }
        guard let pane = currentTab?.focused, let view = terminals[pane] else { return }
        view.window?.makeFirstResponder(view)
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        view.performFindPanelAction(item)
    }

    /// Changes the terminal font by `delta` points; nil goes back to the default size.
    func adjustFontSize(_ delta: Int?) {
        settings.fontSize = delta.map { settings.fontSize + $0 } ?? AppSettings().fontSize
    }

    // MARK: Lookup

    var projectIndex: Int { projects.firstIndex { $0.id == selectedProject } ?? 0 }
    var currentProject: Project { projects[projectIndex] }
    var currentTabIndex: Int? { currentProject.tabs.firstIndex { $0.id == currentProject.selectedTab } }
    var currentTab: Tab? { currentTabIndex.map { currentProject.tabs[$0] } }

    private func location(of pane: UUID) -> (project: Int, tab: Int)? {
        for (p, project) in projects.enumerated() {
            if let t = project.tabs.firstIndex(where: { $0.root.leafIDs.contains(pane) }) { return (p, t) }
        }
        return nil
    }

    private func paneID(of view: TerminalView) -> UUID? {
        terminals.first { $0.value === view }?.key
    }

    /// The pane that has the keyboard right now. An editor's web view hands the keyboard to a view inside itself,
    /// and clicks there never reach the terminal click handler, so `Tab.focused` can lag behind; this asks the window.
    private func paneHoldingKeyboard() -> UUID? {
        var responder: NSResponder? = NSApp.keyWindow?.firstResponder
        while let current = responder {
            if let terminal = current as? TerminalView, let pane = paneID(of: terminal) { return pane }
            if let view = current as? NSView, let pane = editors.first(where: { $0.value.webView === view })?.key { return pane }
            responder = (current as? NSView)?.superview ?? current.nextResponder
        }
        return nil
    }

    // MARK: Terminals

    func terminal(for pane: UUID) -> RemoteTerminalView {
        if let t = terminals[pane] { return t }
        let t = RemoteTerminalView(frame: .zero)
        t.host = self
        applyAppearance(to: t)
        terminals[pane] = t
        var cwd = paneStartDirectory.removeValue(forKey: pane)
            ?? location(of: pane).map { projects[$0.project].tabs[$0.tab].cwd } ?? NSHomeDirectory()
        knownDirectories[pane] = cwd
        if let host = location(of: pane).flatMap({ projects[$0.project].host }) {
            // The shell starts on this Mac and logs in to the server; `cwd` is a folder over there.
            t.startupCommand = SSHCommand.interactiveCommand(host: host, path: cwd, run: paneRunCommand.removeValue(forKey: pane))
            cwd = NSHomeDirectory()
        } else if let (p, _) = location(of: pane) {
            t.linkRoots.update(directory: cwd, project: projects[p].path)
        }
        let shell = ShellChoice.resolve(setting: settings.shell, environment: ProcessInfo.processInfo.environment)
        t.attach(sessionID: pane.uuidString, cwd: cwd, shell: shell)
        return t
    }

    private func applyAppearance(to t: TerminalView) {
        t.applyAppearance(theme: theme, settings: settings, backgroundOpacity: settings.windowTransparency > 0 ? 0 : 1)
    }

    /// Sets the theme for the current macOS appearance (light or dark).
    func selectTheme(_ name: String) {
        if systemDark { settings.darkTheme = name } else { settings.lightTheme = name }
    }

    func applyThemeToAll() {
        terminals.values.forEach { applyAppearance(to: $0) }
        editors.values.forEach { $0.applyTheme(theme, settings: settings) }
        quickTerminal.apply(settings: settings, theme: theme)
    }

    func reloadThemes() {
        themes = ThemeLibrary.all()
        applyThemeToAll()
    }

    func focusTerminal(_ pane: UUID) {
        if let editor = editors[pane] { editor.focus(); return }
        guard let t = terminals[pane] else { return }
        t.window?.makeFirstResponder(t)
    }

    // MARK: Editor

    func editor(for pane: UUID) -> EditorController? { editors[pane] }

    /// Where a newly opened file goes: next to the terminal, or in a tab of its own.
    enum EditorPlacement { case split, tab }

    /// Opens a text file in the current project, or shows the editor that already has it. By default it opens in a
    /// split to the right of the terminal (reusing an editor split that has no unsaved changes), or in a tab when
    /// asked to, when the terminal is too narrow to split, or when the current tab is itself an editor.
    /// Anything that is not editable text goes to the Mac's default app. Returns false when nothing was opened.
    @discardableResult
    func openFile(_ path: String, line: Int? = nil, column: Int? = nil, placement: EditorPlacement = .split) -> Bool {
        let p = projectIndex
        guard !projects[p].isRemote, FileManager.default.fileExists(atPath: path) else { return false }
        // Already open, as a tab of its own or as a split of a terminal tab: show that one.
        for (t, tab) in projects[p].tabs.enumerated() {
            guard let pane = tab.root.leafIDs.first(where: { editors[$0]?.path == path }) else { continue }
            projects[p].selectedTab = tab.id
            projects[p].tabs[t].focused = pane
            if let line { editors[pane]?.goto(line: line, column: column) }
            DispatchQueue.main.async { [weak self] in self?.focusTerminal(pane) }
            return true
        }
        guard let content = TextFile.read(path) else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return true
        }
        let pane = UUID()
        let controller = EditorController(path: path, content: content, line: line, column: column)
        controller.applyTheme(theme, settings: settings)
        controller.onDirtyChange = { [weak self] dirty in
            MainActor.assumeIsolated {
                guard let self, let (p, t) = self.location(of: pane) else { return }
                // The tab shows the dot while any of its editors has unsaved changes.
                self.projects[p].tabs[t].hasUnsavedChanges = self.projects[p].tabs[t].root.leafIDs.contains {
                    $0 == pane ? dirty : self.editors[$0]?.isDirty == true
                }
            }
        }
        if placement == .split, let t = currentTabIndex, projects[p].tabs[t].editorPath == nil,
           let plan = splitPlan(for: projects[p].tabs[t]) {
            editors[pane] = controller
            switch plan {
            case .replace(let old):
                projects[p].tabs[t].root = projects[p].tabs[t].root.replacing(old, with: pane)
                editors[old] = nil
            case .splitAfter(let anchor):
                projects[p].tabs[t].root.split(anchor, axis: .horizontal, newID: pane)
            }
            projects[p].tabs[t].focused = pane
            DispatchQueue.main.async { [weak self] in self?.focusTerminal(pane) }
            return true
        }
        editors[pane] = controller
        var tab = Tab(root: .leaf(pane), focused: pane, cwd: projects[p].path)
        tab.editorPath = path
        projects[p].tabs.append(tab)
        projects[p].selectedTab = tab.id
        DispatchQueue.main.async { [weak self] in self?.focusTerminal(pane) }
        return true
    }

    private enum SplitPlan {
        /// Swap this editor pane's file for the new one.
        case replace(UUID)
        /// Add the editor to the right of this pane.
        case splitAfter(UUID)
    }

    /// An editor split of this tab with nothing unsaved is reused; otherwise the focused pane is split, unless it
    /// is too narrow for two panes side by side.
    private func splitPlan(for tab: Tab) -> SplitPlan? {
        if let reusable = tab.root.leafIDs.first(where: { editors[$0]?.isDirty == false }) { return .replace(reusable) }
        let width = terminals[tab.focused]?.bounds.width ?? .infinity
        return width >= 700 ? .splitAfter(tab.focused) : nil
    }

    /// The tab's split tree without its editor panes: editors are not part of the saved session, and a pane id
    /// left in the tree would come back as a terminal.
    private func rootWithoutEditors(_ tab: Tab) -> (root: SplitNode, focused: UUID) {
        var root = tab.root
        for pane in tab.root.leafIDs where editors[pane] != nil { root = root.removing(pane) ?? root }
        let focused = root.leafIDs.contains(tab.focused) ? tab.focused : (root.leafIDs.first ?? tab.focused)
        return (root, focused)
    }

    func reloadEditorsFromDisk() {
        editors.values.forEach { $0.reloadIfChangedOnDisk() }
    }

    /// Asks what to do with unsaved edits before an editor pane goes away; `proceed` closes it.
    private func confirmClose(_ editor: EditorController, proceed: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Save changes to \((editor.path as NSString).lastPathComponent)?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: editor.save { if $0 { proceed() } }
        case .alertSecondButtonReturn: proceed()
        default: break
        }
    }

    func setFocus(_ pane: UUID) {
        guard let (p, t) = location(of: pane) else { return }
        if projects[p].tabs[t].focused != pane {
            projects[p].tabs[t].focused = pane
            refreshGit()
        }
    }

    // MARK: Projects

    func selectProject(_ id: UUID) {
        guard let target = projects.first(where: { $0.id == id }) else { return }
        if target.id != selectedProject {
            composer.switchProject(target.path, discardCurrent: settings.composerClearOnClose)
        }
        selectedProject = id
        if currentProject.tabs.isEmpty { newTab() }
        refreshGit()
    }

    /// Opens the Add Project panel.
    func addProject() { showAddProject = true }

    func addProject(at url: URL) {
        showAddProject = false
        if let existing = projects.first(where: { $0.host == nil && $0.path == url.path }) {
            selectProject(existing.id)
            return
        }
        let project = Project(id: UUID(), name: url.lastPathComponent, path: url.path)
        projects.append(project)
        persistProjects()
        selectProject(project.id)
    }

    /// A project whose folder is on a server: its tabs log in over ssh and git runs there.
    func addRemoteProject(host rawHost: String, path rawPath: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { path = "~" }
        guard SSHCommand.isValidHost(host) else { return }
        showAddProject = false
        if let existing = projects.first(where: { $0.host == host && $0.path == path }) {
            selectProject(existing.id)
            return
        }
        let folder = path == "~" ? host : (path as NSString).lastPathComponent
        let project = Project(id: UUID(), name: "\(folder) · \(host)", path: path, host: host)
        projects.append(project)
        persistProjects()
        selectProject(project.id)
    }

    func removeProject(_ id: UUID) {
        guard let p = projects.firstIndex(where: { $0.id == id }), !projects[p].isHome else { return }
        for tab in projects[p].tabs {
            for pane in tab.root.leafIDs { forget(pane) }
        }
        grouping.forget(projects[p].key)
        deployCommandsByProject[projects[p].key] = nil
        projects.remove(at: p)
        persistProjects()
        if selectedProject == id { selectProject(Project.homeID) }
    }

    /// Adds a group and returns its id, so the sidebar can start renaming it.
    @discardableResult
    func addGroup() -> UUID { grouping.addGroup() }

    /// Puts a project in `group`, or takes it out of its group when `group` is nil. Home cannot be grouped.
    func moveProject(_ id: UUID, toGroup group: UUID?) {
        guard let project = projects.first(where: { $0.id == id }), !project.isHome else { return }
        grouping.move(project.key, to: group)
    }

    private static let groupingKey = "projectGroups"

    func setProjectIcon(_ id: UUID, _ icon: String?) {
        guard let p = projects.firstIndex(where: { $0.id == id }), !projects[p].isHome else { return }
        projects[p].icon = icon
        persistProjects()
    }

    func setProjectColor(_ id: UUID, _ color: TabColor?) {
        guard let p = projects.firstIndex(where: { $0.id == id }), !projects[p].isHome else { return }
        projects[p].color = color
        persistProjects()
    }
    private static let deployKey = "deployCommands"

    private func saveDeployCommands() {
        if let data = try? JSONEncoder().encode(deployCommandsByProject) {
            UserDefaults.standard.set(data, forKey: Self.deployKey)
        }
    }

    func deployCommands(for project: Project) -> [DeployCommand] {
        deployCommandsByProject[project.key] ?? DeployCommand.defaults
    }

    func setDeployCommands(_ commands: [DeployCommand], for project: Project) {
        deployCommandsByProject[project.key] = commands == DeployCommand.defaults ? nil : commands
    }

    /// Opens a new tab in the current server project that runs `command` in the project's folder, then stays a normal shell.
    func runDeploy(_ command: DeployCommand) {
        let p = projectIndex
        guard projects[p].isRemote, !command.command.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let pane = UUID()
        paneRunCommand[pane] = command.command
        // Where the current terminal is, not where the project was added.
        var tab = Tab(root: .leaf(pane), focused: pane, cwd: currentTab?.cwd ?? projects[p].path)
        tab.customTitle = command.title
        projects[p].tabs.append(tab)
        projects[p].selectedTab = tab.id
    }

    private func saveGrouping() {
        if let data = try? JSONEncoder().encode(grouping) {
            UserDefaults.standard.set(data, forKey: Self.groupingKey)
        }
    }

    private func persistProjects() {
        let stored = projects.filter { !$0.isHome }.map { StoredProject(name: $0.name, path: $0.path, host: $0.host, icon: $0.icon, color: $0.color?.rawValue) }
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: Tabs & panes

    func newTab(at index: Int? = nil) {
        let p = projectIndex
        let pane = UUID()
        let tab = Tab(root: .leaf(pane), focused: pane, cwd: projects[p].path)
        if let index, index <= projects[p].tabs.count {
            projects[p].tabs.insert(tab, at: index)
        } else {
            projects[p].tabs.append(tab)
        }
        projects[p].selectedTab = tab.id
        refreshGit()
    }

    private var tabInfos: [TabInfo] { currentProject.tabs.map { TabInfo(id: $0.id, isPinned: $0.isPinned) } }

    func newTab(beside id: UUID, side: TabSide) {
        newTab(at: TabArrangement.insertionIndex(in: tabInfos, beside: id, side: side))
    }

    func renameTab(_ id: UUID, to name: String) {
        guard let t = currentProject.tabs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        projects[projectIndex].tabs[t].customTitle = trimmed.isEmpty ? nil : trimmed
    }

    func setTabColor(_ id: UUID, _ color: TabColor?) {
        guard let t = currentProject.tabs.firstIndex(where: { $0.id == id }) else { return }
        projects[projectIndex].tabs[t].color = color
    }

    func togglePin(_ id: UUID) {
        guard let t = currentProject.tabs.firstIndex(where: { $0.id == id }) else { return }
        let p = projectIndex
        projects[p].tabs[t].isPinned.toggle()
        projects[p].tabs = TabArrangement.normalized(projects[p].tabs, isPinned: \.isPinned)
    }

    func closableTabs(_ scope: TabCloseScope, of id: UUID) -> [UUID] {
        TabArrangement.closable(in: tabInfos, anchor: id, scope: scope)
    }

    func closeTabs(_ scope: TabCloseScope, of id: UUID) {
        closableTabs(scope, of: id).forEach { closeTab($0) }
    }

    func closeSelectedTab() {
        if let id = currentProject.selectedTab { closeTab(id) }
    }

    func selectTab(_ id: UUID) {
        projects[projectIndex].selectedTab = id
        refreshGit()
    }

    func selectTab(_ id: UUID, in projectID: UUID) {
        selectProject(projectID)
        selectTab(id)
    }

    func newTab(in projectID: UUID) {
        selectProject(projectID)
        newTab()
    }

    func cycleTab(_ step: Int) {
        let tabs = currentProject.tabs
        guard tabs.count > 1, let i = currentTabIndex else { return }
        selectTab(tabs[(i + step + tabs.count) % tabs.count].id)
    }

    func split(_ axis: SplitAxis) {
        guard let t = currentTabIndex else { return }
        let p = projectIndex
        let new = UUID()
        let startDirectory = settings.newPaneDirectory == .project ? projects[p].path : projects[p].tabs[t].cwd
        paneStartDirectory[new] = startDirectory
        knownDirectories[new] = startDirectory
        if projects[p].tabs[t].root.split(projects[p].tabs[t].focused, axis: axis, newID: new) {            projects[p].tabs[t].focused = new
            DispatchQueue.main.async { [weak self] in self?.focusTerminal(new) }
        } else {
            paneStartDirectory[new] = nil
            knownDirectories[new] = nil
        }
    }

    func closeFocusedPane() {
        guard let tab = currentTab else { return }
        // What has the keyboard wins over the recorded focus, so ⌘W closes the editor you are typing in.
        let held = paneHoldingKeyboard().flatMap { tab.root.leafIDs.contains($0) ? $0 : nil }
        closePane(held ?? tab.focused)
    }

    func closePane(_ pane: UUID) {
        if let editor = editors[pane], editor.isDirty {
            confirmClose(editor) { [weak self] in self?.removePane(pane) }
        } else {
            removePane(pane)
        }
    }

    /// Ends the pane's shell and drops everything kept for it: its editor, its folders, and the state of a
    /// command that was still running when it closed.
    private func forget(_ pane: UUID) {
        editors[pane] = nil
        terminals.removeValue(forKey: pane)?.endSession()
        knownDirectories[pane] = nil
        paneStartDirectory[pane] = nil
        paneRunCommand[pane] = nil
        hiddenSince[pane] = nil
        busySince[pane] = nil
        busyCommand[pane] = nil
    }

    private func removePane(_ pane: UUID) {
        guard let (p, t) = location(of: pane) else { return }
        forget(pane)
        if let root = projects[p].tabs[t].root.removing(pane) {
            projects[p].tabs[t].root = root
            if projects[p].tabs[t].focused == pane, let next = root.leafIDs.first {
                projects[p].tabs[t].focused = next
                DispatchQueue.main.async { [weak self] in self?.focusTerminal(next) }
            }
        } else {
            projects[p].tabs.remove(at: t)
            if projects[p].tabs.isEmpty {
                projects[p].selectedTab = nil
                if p == projectIndex { newTab() }
            } else {
                projects[p].selectedTab = projects[p].tabs[min(t, projects[p].tabs.count - 1)].id
            }
        }
    }

    /// Closes a tab in any project, so the sidebar can close tabs without switching to their project.
    func closeTab(_ id: UUID) {
        guard let tab = projects.lazy.flatMap(\.tabs).first(where: { $0.id == id }) else { return }
        tab.root.leafIDs.forEach { closePane($0) }
    }

    // MARK: Composer

    func toggleComposer() {
        if composer.isOpen { closeComposer() } else { composer.isOpen = true }
    }

    /// Types a shell-quoted path at the focused pane's prompt, without pressing Return.
    func insertIntoTerminal(path: String) {
        guard let pane = currentTab?.focused, let view = terminals[pane] else { return }
        view.send(txt: ShellQuote.quote(path) + " ")
        focusTerminal(pane)
    }

    func closeComposer() {
        composer.isOpen = false
        if settings.composerClearOnClose { composer.draft = "" }
        if let pane = currentTab?.focused {
            DispatchQueue.main.async { [weak self] in self?.focusTerminal(pane) }
        }
    }

    /// Sends the selection (or the whole draft) to the focused pane, or to every visible pane.
    func sendComposer(pressReturn: Bool) {
        let selection = composer.selection
        let text = selection?.text ?? composer.draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let tab = currentTab else {
            composer.errorMessage = "There is no terminal to send to."
            return
        }
        let panes = composer.sendToAll ? tab.root.leafIDs : [tab.focused]
        let views = panes.compactMap { terminals[$0] }
        guard !views.isEmpty else {
            composer.errorMessage = "There is no terminal to send to."
            return
        }
        for view in views { deliver(text, pressReturn: pressReturn, to: view) }
        if settings.composerClearAfterSending {
            if let selection { composer.remove(range: selection.range) } else { composer.draft = "" }
        }
    }

    /// Ctrl+U clears whatever is typed at the prompt, then the text goes in as a paste so that
    /// multi-line text is not executed line by line, and Return follows if asked for.
    private func deliver(_ text: String, pressReturn: Bool, to view: TerminalView) {
        view.send(txt: "\u{15}")
        view.pasteText(text)
        if pressReturn { view.send(txt: "\r") }
    }

    // MARK: Git

    /// Points the git model at the current terminal's directory.
    func refreshGit() {
        gitModel.setContext(currentTab?.cwd, host: currentProject.host)
    }

    // MARK: RemoteTerminalDelegate

    func remoteTerminal(_ view: RemoteTerminalView, titleChanged title: String) {
        guard let pane = paneID(of: view), let (p, t) = location(of: pane),
              projects[p].tabs[t].focused == pane else { return }
        projects[p].tabs[t].title = title
    }

    func remoteTerminal(_ view: RemoteTerminalView, directoryChanged directory: String?) {
        guard let directory, let path = URL(string: directory)?.path,
              let pane = paneID(of: view), let (p, t) = location(of: pane),
              projects[p].tabs[t].focused == pane else { return }
        // In a server project only a report from another machine counts; this Mac's shell reports its own folder
        // before and after ssh runs, which would replace the server folder git follows.
        if projects[p].isRemote, SSHCommand.isThisMac(host: URL(string: directory)?.host) { return }
        projects[p].tabs[t].cwd = path
        knownDirectories[pane] = path
        refreshGit()
    }

    func remoteTerminalBell(_ view: RemoteTerminalView) {
        guard let pane = paneID(of: view), isBackground(pane) else { NSSound.beep(); return }
        notify(pane: pane, title: "Terminal bell", body: busyCommand[pane] ?? "A terminal needs attention")
    }

    func remoteTerminalEnded(_ view: RemoteTerminalView) {
        if let pane = paneID(of: view) { closePane(pane) }
    }

    // MARK: Terminal server

    /// "Project · Tab" for a server session id, or nil when no open tab uses it.
    func paneLabel(_ sessionID: String) -> String? {
        guard let pane = UUID(uuidString: sessionID), let (p, t) = location(of: pane) else { return nil }
        return "\(projects[p].name) · \(projects[p].tabs[t].displayTitle)"
    }

    /// The server is an older build than this app and terminals are running in it.
    static func offerServerRestart(terminals: Int) {
        let alert = NSAlert()
        alert.messageText = "The terminal server is from an older version"
        alert.informativeText = "Restarting it applies the latest fixes, but ends \(terminals) running terminal\(terminals == 1 ? "" : "s"). You can also do it later with Stop Terminal Server in the app menu."
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Restart Server")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        TerminalControl.shutdown(socketPath: TerminalServerLocation.socketPath)
        DispatchQueue.global().async {
            usleep(800_000)
            TerminalServerLocation.ensureRunning()
        }
    }

    /// Ends every shell and stops the server, after confirming.
    func stopTerminalServer() {
        let alert = NSAlert()
        alert.messageText = "Stop the terminal server?"
        alert.informativeText = "This ends every running terminal, including programs running in them."
        alert.addButton(withTitle: "Stop Server")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        TerminalControl.shutdown(socketPath: TerminalServerLocation.socketPath)
    }

    /// Ends server sessions that no pane refers to (closed while the app was not running, or left
    /// over when tabs are not restored).
    private func endOrphanedSessions() {
        let live = Set(projects.flatMap { $0.tabs.flatMap { $0.root.leafIDs.map(\.uuidString) } })
        DispatchQueue.global().async {
            guard let sessions = TerminalControl.sessions(socketPath: TerminalServerLocation.socketPath) else { return }
            let orphans = sessions.map(\.id).filter { !live.contains($0) }
            if !orphans.isEmpty { TerminalControl.end(sessionIDs: orphans, socketPath: TerminalServerLocation.socketPath) }
        }
    }

    private func endAllSessions() {
        let ids = projects.flatMap { $0.tabs.flatMap { $0.root.leafIDs.map(\.uuidString) } }
        TerminalControl.end(sessionIDs: ids, socketPath: TerminalServerLocation.socketPath)
    }
}
