import AppKit
import PanelyCore
import SwiftTerm

extension TerminalView {
    static var dropTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .png, .tiff, .URL, .string] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    func dragOperation(for info: NSDraggingInfo) -> NSDragOperation {
        info.draggingPasteboard.availableType(from: Self.dropTypes) == nil ? [] : .copy
    }

    /// Pastes `text` the way a real paste would, so programs that turned on bracketed paste (Claude
    /// Code, Codex) see it as pasted input and can recognise a file path in it.
    func pasteText(_ text: String) {
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        board.clearContents()
        board.setString(text, forType: .string)
        paste(self)
        board.clearContents()
        for entry in saved {
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            board.writeObjects([item])
        }
        window?.makeFirstResponder(self)
    }

    /// Pastes what was dropped: file paths (escaped), a screenshot thumbnail or other promised files
    /// saved to a temporary folder, an image saved to a temporary file, a link or plain text.
    func insertDropped(_ info: NSDraggingInfo) -> Bool {
        let board = info.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            pasteText(urls.map { ShellQuote.escape($0.path) }.joined(separator: " ") + " ")
            return true
        }
        if let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !receivers.isEmpty {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("panely-drop-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let group = DispatchGroup()
            var received: [URL] = []
            for receiver in receivers {
                group.enter()
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                    if error == nil { received.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                guard !received.isEmpty else { return }
                self?.pasteText(received.map { ShellQuote.escape($0.path) }.joined(separator: " ") + " ")
            }
            return true
        }
        var text: String?
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff),
           let image = NSImage(data: data), let png = NSBitmapImageRep(data: image.tiffRepresentation ?? data)?
               .representation(using: .png, properties: [:]) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("panely-drop-\(UUID().uuidString.prefix(8)).png")
            if (try? png.write(to: url)) != nil { text = ShellQuote.escape(url.path) }
        } else if let string = board.string(forType: .URL) ?? board.string(forType: .string), !string.isEmpty {
            text = string
        }
        guard let text else { return false }
        pasteText(text + " ")
        return true
    }

    /// Right-click menu: Copy, Paste and Select All.
    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copyItem = NSMenuItem(title: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "")
        copyItem.target = self
        copyItem.isEnabled = selectionActive
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "")
        pasteItem.target = self
        pasteItem.isEnabled = NSPasteboard.general.string(forType: .string) != nil
        let selectItem = NSMenuItem(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "")
        selectItem.target = self
        [copyItem, pasteItem, .separator(), selectItem].forEach(menu.addItem)
        return menu
    }

    /// Font and colors for a theme. `backgroundOpacity` below 1 needs a non-opaque window.
    func applyAppearance(theme: ThemeDefinition, settings: AppSettings, backgroundOpacity: CGFloat = 1) {
        let size = CGFloat(settings.fontSize)
        let wanted = NSFontManager.shared.font(withFamily: settings.fontFamily, traits: [], weight: 5, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        if font != wanted { font = wanted }
        installColors(theme.ansi.map(\.termColor))
        nativeBackgroundColor = NSColor(hex: theme.background.hex).withAlphaComponent(backgroundOpacity)
        nativeForegroundColor = NSColor(hex: theme.foreground.hex)
        caretColor = NSColor(hex: theme.cursor.hex)
        selectedTextBackgroundColor = NSColor(hex: theme.selection.hex)
    }
}

/// Borderless floating panel that can take keyboard focus without activating the whole app,
/// so showing it does not drag the main window to the front.
final class QuickPanel: NSPanel {
    weak var terminal: PaneTerminalView?
    var onHide: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The app is usually not active here, so the menu bar's shortcuts do not reach us.
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "v": terminal?.paste(self); return true
        case "c": terminal?.copy(self); return true
        case "w": onHide?(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// A persistent home-directory shell in a floating panel, toggled by a system-wide shortcut.
@MainActor
final class QuickTerminalController: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    @Published private(set) var shortcutError: String?

    private var settings = AppSettings()
    private var theme = ThemeDefinition.panelyDark
    private let hotKey = GlobalHotKey()
    private var attempted: KeyShortcut?
    private var panel: QuickPanel?
    private var container: NSView?
    private var effect: NSVisualEffectView?
    private var terminal: PaneTerminalView?
    private var resignObserver: NSObjectProtocol?

    func apply(settings: AppSettings, theme: ThemeDefinition) {
        self.settings = settings
        self.theme = theme
        AppDelegate.keepAlive = settings.quickTerminalEnabled && settings.quickTerminalShortcut != nil
        updateHotKey()
        if !settings.quickTerminalEnabled { hide() }
        refreshAppearance()
    }

    private func updateHotKey() {
        let wanted = settings.quickTerminalEnabled ? settings.quickTerminalShortcut : nil
        guard wanted != attempted else { return }
        attempted = wanted
        hotKey.unregister()
        shortcutError = nil
        if let wanted, !hotKey.register(wanted, action: { [weak self] in self?.toggle() }) {
            shortcutError = "This shortcut is already used by macOS or another app."
        }
    }

    // MARK: Show / hide

    func toggle() {
        if let panel, panel.isVisible, panel.isKeyWindow { hide() } else { show() }
    }

    func show() {
        guard settings.quickTerminalEnabled else { return }
        ensurePanel()
        ensureTerminal()
        guard let panel, let terminal else { return }
        refreshAppearance()
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(terminal)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2 + visible.height * 0.08
        ))
    }

    // MARK: Building

    private func ensurePanel() {
        guard panel == nil else { return }
        let size = NSSize(width: settings.quickTerminalWidth, height: settings.quickTerminalHeight)
        let panel = QuickPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onHide = { [weak self] in self?.hide() }

        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(effect)
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            effect.topAnchor.constraint(equalTo: container.topAnchor),
            effect.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        panel.contentView = container
        self.panel = panel
        self.container = container
        self.effect = effect

        // Like Spotlight: clicking elsewhere puts it away.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func ensureTerminal() {
        guard terminal == nil, let container, let panel else { return }
        let t = PaneTerminalView(frame: .zero)
        t.processDelegate = self
        t.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(t)
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            t.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            t.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            t.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        terminal = t
        panel.terminal = t
        t.applyAppearance(theme: theme, settings: settings, backgroundOpacity: opacity)
        let shell = ShellChoice.resolve(setting: settings.shell, environment: ProcessInfo.processInfo.environment)
        t.startProcess(
            executable: shell, args: ["-l"], environment: nil,
            execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: NSHomeDirectory()
        )
    }

    private var opacity: CGFloat { 1 - CGFloat(settings.quickTerminalTransparency) / 100 }

    private func refreshAppearance() {
        guard let panel, let container, let effect else { return }
        effect.alphaValue = CGFloat(settings.quickTerminalVibrancy) / 100
        effect.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        container.layer?.borderColor = NSColor(hex: theme.border.hex).withAlphaComponent(0.8).cgColor
        terminal?.applyAppearance(theme: theme, settings: settings, backgroundOpacity: opacity)

        let size = NSSize(width: settings.quickTerminalWidth, height: settings.quickTerminalHeight)
        if panel.contentRect(forFrameRect: panel.frame).size != size {
            let top = panel.frame.maxY, midX = panel.frame.midX
            panel.setContentSize(size)
            if panel.isVisible { panel.setFrameOrigin(NSPoint(x: midX - panel.frame.width / 2, y: top - panel.frame.height)) }
        }
    }

    // MARK: LocalProcessTerminalViewDelegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    /// The shell exited (the user typed `exit`): put the panel away; the next show starts a new shell.
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        MainActor.assumeIsolated {
            guard let dead = terminal, dead === source else { return }
            hide()
            dead.removeFromSuperview()
            terminal = nil
            panel?.terminal = nil
        }
    }
}
