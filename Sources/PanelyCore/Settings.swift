import Foundation

public enum CollapsedSidebarStyle: String, Sendable, CaseIterable {
    case icons
    case hidden
}

public enum NewPaneDirectory: String, Sendable, CaseIterable {
    case project
    case currentPane = "current_pane"
}

public enum WindowEffect: String, Sendable, CaseIterable {
    case none, blur, glass
}

public struct AppSettings: Equatable, Sendable {
    public var lightTheme = "Panely Light"
    public var darkTheme = "Panely"
    public var expandSidebar = true
    public var showStatusBar = true
    public var collapsedSidebarStyle: CollapsedSidebarStyle = .icons
    public var sidebarVibrancy = true
    /// Percent of the window background that is see-through (0 = solid).
    public var windowTransparency = 0 {
        didSet { windowTransparency = min(100, max(0, windowTransparency)) }
    }
    /// What shows behind a see-through window: the desktop, a blurred desktop, or macOS 26 glass.
    public var windowEffect: WindowEffect = .blur
    public static let sidebarWidthRange = 160...420
    public var sidebarWidth = 200 {
        didSet { sidebarWidth = min(Self.sidebarWidthRange.upperBound, max(Self.sidebarWidthRange.lowerBound, sidebarWidth)) }
    }
    public var sidebarVibrancyLevel = 50 {
        didSet { sidebarVibrancyLevel = min(100, max(0, sidebarVibrancyLevel)) }
    }

    public static let fontSizeRange = 6...72
    public var fontFamily = "Menlo"
    public var fontSize = 13 {
        didSet { fontSize = min(Self.fontSizeRange.upperBound, max(Self.fontSizeRange.lowerBound, fontSize)) }
    }
    public var copyOnSelect = false
    public var newPaneDirectory: NewPaneDirectory = .project

    public static let quickTerminalWidthRange = 480...1200
    public static let quickTerminalHeightRange = 280...800
    public static let quickTerminalDefaultSize = (width: 720, height: 430)
    public var quickTerminalEnabled = true
    public var quickTerminalShortcut: KeyShortcut?
    public var quickTerminalWidth = 720 {
        didSet { quickTerminalWidth = Self.clamp(quickTerminalWidth, Self.quickTerminalWidthRange) }
    }
    public var quickTerminalHeight = 430 {
        didSet { quickTerminalHeight = Self.clamp(quickTerminalHeight, Self.quickTerminalHeightRange) }
    }
    /// Percent of the terminal background that is see-through.
    public var quickTerminalTransparency = 15 {
        didSet { quickTerminalTransparency = Self.clamp(quickTerminalTransparency, 0...100) }
    }
    /// Percent of the macOS blur material mixed in behind the terminal.
    public var quickTerminalVibrancy = 50 {
        didSet { quickTerminalVibrancy = Self.clamp(quickTerminalVibrancy, 0...100) }
    }

    public var restoreSession = true
    /// Shells keep running in the terminal server after the app quits and are picked up again on launch.
    public var keepTerminalsRunning = true
    /// Shell for new terminals; empty uses the system default ($SHELL).
    public var shell = ""
    /// Notify when a long command finishes or a terminal rings its bell while you are elsewhere.
    public var notificationsEnabled = true
    public static let composerLineHeightRange = 1.1...2.0
    public var composerClearAfterSending = false
    public var composerClearOnClose = false
    public var composerFont = "SF Mono"
    public var composerLineHeight = 1.2 {
        didSet { composerLineHeight = Self.clampLineHeight(composerLineHeight) }
    }

    static func clampLineHeight(_ value: Double) -> Double {
        (min(Self.composerLineHeightRange.upperBound, max(Self.composerLineHeightRange.lowerBound, value)) * 10).rounded() / 10
    }

    static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }

    public init() {}

    public init(toml text: String) {
        let a = TOML.parse(text)["appearance"] ?? [:]
        if case .string(let v)? = a["light_theme"] { lightTheme = v }
        if case .string(let v)? = a["dark_theme"] { darkTheme = v == "Panely Dark" ? "Panely" : v } // renamed
        if case .bool(let v)? = a["expand_sidebar"] { expandSidebar = v }
        if case .bool(let v)? = a["show_status_bar"] { showStatusBar = v }
        if case .string(let v)? = a["collapsed_sidebar_style"], let s = CollapsedSidebarStyle(rawValue: v) {
            collapsedSidebarStyle = s
        }
        if case .bool(let v)? = a["sidebar_vibrancy"] { sidebarVibrancy = v }
        if case .int(let v)? = a["window_transparency"] { windowTransparency = min(100, max(0, v)) }
        if case .string(let v)? = a["window_effect"], let e = WindowEffect(rawValue: v) { windowEffect = e }
        if case .int(let v)? = a["sidebar_width"] {
            sidebarWidth = min(Self.sidebarWidthRange.upperBound, max(Self.sidebarWidthRange.lowerBound, v))
        }
        let t = TOML.parse(text)["terminal"] ?? [:]
        if case .string(let v)? = t["font_family"], !v.isEmpty { fontFamily = v }
        if case .int(let v)? = t["font_size"] {
            fontSize = min(Self.fontSizeRange.upperBound, max(Self.fontSizeRange.lowerBound, v))
        }
        if case .bool(let v)? = t["copy_on_select"] { copyOnSelect = v }
        if case .string(let v)? = t["new_pane_directory"], let d = NewPaneDirectory(rawValue: v) { newPaneDirectory = d }
        let q = TOML.parse(text)["quick_terminal"] ?? [:]
        if case .bool(let v)? = q["enabled"] { quickTerminalEnabled = v }
        if case .string(let v)? = q["shortcut"] { quickTerminalShortcut = KeyShortcut(serialized: v) }
        if case .int(let v)? = q["width"] { quickTerminalWidth = Self.clamp(v, Self.quickTerminalWidthRange) }
        if case .int(let v)? = q["height"] { quickTerminalHeight = Self.clamp(v, Self.quickTerminalHeightRange) }
        if case .int(let v)? = q["transparency"] { quickTerminalTransparency = Self.clamp(v, 0...100) }
        if case .int(let v)? = q["vibrancy"] { quickTerminalVibrancy = Self.clamp(v, 0...100) }
        let g = TOML.parse(text)["general"] ?? [:]
        if case .bool(let v)? = g["restore_tabs"] { restoreSession = v }
        if case .bool(let v)? = g["keep_terminals_running"] { keepTerminalsRunning = v }
        if case .bool(let v)? = g["notifications"] { notificationsEnabled = v }
        if case .string(let v)? = g["shell"] { shell = v }
        let c = TOML.parse(text)["composer"] ?? [:]
        if case .bool(let v)? = c["clear_after_sending"] { composerClearAfterSending = v }
        if case .bool(let v)? = c["clear_on_close"] { composerClearOnClose = v }
        if case .string(let v)? = c["font"], !v.isEmpty { composerFont = v }
        if case .double(let v)? = c["line_height"] { composerLineHeight = Self.clampLineHeight(v) }
        if case .int(let v)? = c["line_height"] { composerLineHeight = Self.clampLineHeight(Double(v)) }
        if case .int(let v)? = a["sidebar_vibrancy_level"] { sidebarVibrancyLevel = min(100, max(0, v)) }
    }

    public func toTOML() -> String {
        """
        # Panely settings

        [appearance]
        light_theme = \(TOML.quote(lightTheme))
        dark_theme = \(TOML.quote(darkTheme))
        expand_sidebar = \(expandSidebar)
        show_status_bar = \(showStatusBar)
        collapsed_sidebar_style = \(TOML.quote(collapsedSidebarStyle.rawValue))
        sidebar_width = \(sidebarWidth)
        sidebar_vibrancy = \(sidebarVibrancy)
        sidebar_vibrancy_level = \(sidebarVibrancyLevel)
        window_transparency = \(windowTransparency)
        window_effect = \(TOML.quote(windowEffect.rawValue))

        [terminal]
        font_family = \(TOML.quote(fontFamily))
        font_size = \(fontSize)
        copy_on_select = \(copyOnSelect)
        new_pane_directory = \(TOML.quote(newPaneDirectory.rawValue))

        [general]
        restore_tabs = \(restoreSession)
        keep_terminals_running = \(keepTerminalsRunning)
        notifications = \(notificationsEnabled)
        shell = \(TOML.quote(shell))

        [composer]
        clear_after_sending = \(composerClearAfterSending)
        clear_on_close = \(composerClearOnClose)
        font = \(TOML.quote(composerFont))
        line_height = \(String(format: "%.1f", composerLineHeight))

        [quick_terminal]
        enabled = \(quickTerminalEnabled)
        shortcut = \(TOML.quote(quickTerminalShortcut?.serialized ?? ""))
        width = \(quickTerminalWidth)
        height = \(quickTerminalHeight)
        transparency = \(quickTerminalTransparency)
        vibrancy = \(quickTerminalVibrancy)

        """
    }
}
