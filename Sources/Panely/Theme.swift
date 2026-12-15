import AppKit
import PanelyCore
import SwiftUI

/// SwiftUI colors for the interface, derived from the active ThemeDefinition.
struct Palette {
    let background, chrome, sidebar, selected, hover, border, text, dim, faint, accent, accentForeground: Color
    let danger, success, warning, info: Color

    /// `surfaceOpacity` below 1 makes the large background fills see-through (window transparency).
    init(_ t: ThemeDefinition, surfaceOpacity: Double = 1) {
        func color(_ c: HexColor) -> Color { Color(hex: c.hex) }
        background = color(t.background).opacity(surfaceOpacity)
        chrome = color(t.chrome).opacity(surfaceOpacity)
        if surfaceOpacity < 1 {
            // Solid mixed colors would look like dark patches on a see-through window, so use
            // translucent foreground overlays that follow whatever is behind.
            let fg = color(t.foreground)
            sidebar = color(t.background).opacity(surfaceOpacity)
            selected = fg.opacity(0.10)
            hover = fg.opacity(0.06)
            border = fg.opacity(0.14)
        } else {
            sidebar = color(t.sidebar)
            selected = color(t.selected)
            hover = color(t.hover)
            border = color(t.border)
        }
        text = color(t.text)
        dim = color(t.dim)
        faint = color(t.faint)
        accent = color(t.accent)
        accentForeground = color(t.accentForeground)
        danger = color(t.danger)
        success = color(t.success)
        warning = color(t.warning)
        info = color(t.info)
    }

    /// Badge color for a git status letter, taken from the theme's ANSI colors.
    func gitBadge(_ letter: Character) -> Color {
        switch letter {
        case "A", "U": return success
        case "D": return danger
        case "R", "C": return accent
        default: return warning
        }
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(.panelyDark)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

enum Theme {
    static let avatarPalette: [Color] = [
        Color(hex: 0xE8C547), Color(hex: 0x6CC3A0), Color(hex: 0xE57373),
        Color(hex: 0x9C7BEA), Color(hex: 0x5BA4E6), Color(hex: 0xE59A4F),
    ]
}

enum ThemeLibrary {
    static var userDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Panely/Themes", isDirectory: true)
    }

    /// Panely's built-in themes plus the user's own. User files are JSON (`*.json`) or Ghostty format
    /// (any other name) and replace built-in themes of the same name.
    static func all() -> [ThemeDefinition] {
        ThemeCatalog.merged(ThemeDefinition.builtIn, ThemeCatalog.load(directory: userDirectory))
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension Workspace {
    /// Opacity of the window's background fills, from the transparency setting.
    var surfaceOpacity: Double { 1 - Double(settings.windowTransparency) / 100 }
    var palette: Palette { Palette(theme, surfaceOpacity: surfaceOpacity) }
}

/// Makes the hosting window see-through and puts the chosen effect behind the content.
struct WindowBackdrop: NSViewRepresentable {
    let transparency: Int
    let effect: WindowEffect
    let isDark: Bool

    /// Keeps the effect view sized to the container and configures the window once it is attached.
    final class Container: NSView {
        var see = false
        var isDark = true
        var shown: WindowEffect?
        var child: NSView? {
            didSet {
                oldValue?.removeFromSuperview()
                if let child { child.frame = bounds; addSubview(child) }
            }
        }

        override func layout() {
            super.layout()
            child?.frame = bounds
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }

        func configureWindow() {
            guard let window else { return }
            window.isOpaque = !see
            // Glass and blur follow the window's appearance, so match the theme rather than macOS.
            window.appearance = see ? NSAppearance(named: isDark ? .darkAqua : .aqua) : nil
            window.backgroundColor = see ? .clear : .windowBackgroundColor
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ view: Container, context: Context) {
        view.see = transparency > 0
        view.isDark = isDark
        let wanted: WindowEffect? = view.see ? effect : nil
        if view.shown != wanted {
            view.shown = wanted
            view.child = wanted.flatMap(Self.makeBackdrop)
        }
        view.configureWindow()
    }

    private static func makeBackdrop(_ effect: WindowEffect) -> NSView? {
        switch effect {
        case .none:
            return nil
        case .blur:
            let v = NSVisualEffectView()
            v.material = .underWindowBackground
            v.blendingMode = .behindWindow
            v.state = .active
            return v
        case .glass:
            if #available(macOS 26.0, *) {
                let g = NSGlassEffectView()
                g.cornerRadius = 0
                return g
            }
            return makeBackdrop(.blur)
        }
    }
}
