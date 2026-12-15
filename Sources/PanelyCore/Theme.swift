import Foundation

public struct HexColor: Codable, Equatable, Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public static let black = HexColor(hex: 0x000000)
    public static let white = HexColor(hex: 0xFFFFFF)

    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }

    public init(hex: UInt32) {
        self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF))
    }

    /// Accepts "#RRGGBB" or "RRGGBB".
    public init?(string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let c = HexColor(string: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid color \(s)"))
        }
        self = c
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }

    public var hex: UInt32 { UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }
    public var string: String { String(format: "#%06X", hex) }

    /// Perceived brightness in 0...1.
    public var luminance: Double { (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255 }

    /// WCAG relative luminance in 0...1, from linear-light sRGB.
    public var relativeLuminance: Double {
        0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    /// WCAG contrast ratio between two colors, 1...21.
    public func contrast(with other: HexColor) -> Double {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Moves `amount` (0...1) of the way from self toward `other`.
    public func mixed(with other: HexColor, _ amount: Double) -> HexColor {
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8((Double(a) + (Double(b) - Double(a)) * amount).rounded())
        }
        return HexColor(r: mix(r, other.r), g: mix(g, other.g), b: mix(b, other.b))
    }
}

// MARK: OKLab

/// A color in OKLab, where equal steps in `l` look like equal steps in lightness.
public struct OKLab: Equatable, Sendable {
    public var l: Double
    public var a: Double
    public var b: Double
}

extension HexColor {
    fileprivate static func linear(_ v: UInt8) -> Double {
        let c = Double(v) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    fileprivate static func encoded(_ c: Double) -> UInt8 {
        let v = min(max(c, 0), 1)
        let e = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt8((e * 255).rounded())
    }

    public var oklab: OKLab {
        let (r, g, b) = (Self.linear(r), Self.linear(g), Self.linear(b))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return OKLab(
            l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    public init(_ c: OKLab) {
        let l = pow(c.l + 0.3963377774 * c.a + 0.2158037573 * c.b, 3)
        let m = pow(c.l - 0.1055613458 * c.a - 0.0638541728 * c.b, 3)
        let s = pow(c.l - 0.0894841775 * c.a - 1.2914855480 * c.b, 3)
        self.init(
            r: Self.encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            g: Self.encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            b: Self.encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        )
    }

    /// Mixes in OKLab, so the halfway point also looks halfway.
    public func blended(with other: HexColor, _ amount: Double) -> HexColor {
        let (x, y) = (oklab, other.oklab)
        return HexColor(OKLab(l: x.l + (y.l - x.l) * amount, a: x.a + (y.a - x.a) * amount, b: x.b + (y.b - x.b) * amount))
    }

    /// The same color `delta` lighter (or darker, when negative) in OKLab, pulled `tint` of the
    /// way toward the hue of `toward`.
    public func lifted(_ delta: Double, tint: Double = 0, toward: HexColor? = nil) -> HexColor {
        var c = oklab
        c.l = min(max(c.l + delta, 0), 1)
        if let t = toward?.oklab {
            c.a += (t.a - c.a) * tint
            c.b += (t.b - c.b) * tint
        }
        return HexColor(c)
    }
}

public struct ThemeDefinition: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var background: HexColor
    public var foreground: HexColor
    public var cursor: HexColor
    public var selection: HexColor
    public var accent: HexColor
    /// 16 ANSI colors: 0-7 normal, 8-15 bright.
    public var ansi: [HexColor]

    public var id: String { name }

    public init(name: String, background: HexColor, foreground: HexColor, cursor: HexColor,
                selection: HexColor, accent: HexColor, ansi: [HexColor]) {
        precondition(ansi.count == 16, "A theme needs exactly 16 ANSI colors")
        self.name = name; self.background = background; self.foreground = foreground
        self.cursor = cursor; self.selection = selection; self.accent = accent; self.ansi = ansi
    }

    private enum CodingKeys: String, CodingKey {
        case name, background, foreground, cursor, selection, accent, ansi
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ansi = try c.decode([HexColor].self, forKey: .ansi)
        guard ansi.count == 16 else {
            throw DecodingError.dataCorruptedError(forKey: .ansi, in: c, debugDescription: "Expected 16 ANSI colors")
        }
        let bg = try c.decode(HexColor.self, forKey: .background)
        let fg = try c.decode(HexColor.self, forKey: .foreground)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            background: bg, foreground: fg,
            cursor: try c.decodeIfPresent(HexColor.self, forKey: .cursor) ?? fg,
            selection: try c.decodeIfPresent(HexColor.self, forKey: .selection) ?? bg.mixed(with: fg, 0.25),
            accent: try c.decodeIfPresent(HexColor.self, forKey: .accent) ?? ansi[4],
            ansi: ansi
        )
    }

    // MARK: Interface colors
    // Surfaces are the background moved in OKLab lightness by fixed steps: up on dark themes,
    // down on light ones (where the eye notices smaller steps). Selected surfaces take a little
    // of the accent's hue. Secondary text is the foreground blended toward the background in OKLab.

    /// +1 on dark themes, -0.8 on light ones.
    private var step: Double { isDark ? 1 : -0.8 }

    /// Title bar, tab strip, status bar and terminal share one flat color.
    public var chrome: HexColor { background }
    /// Expanded sidebar and popovers.
    public var raised: HexColor { background.lifted(0.030 * step) }
    public var sidebar: HexColor { raised }
    public var hover: HexColor { background.lifted(0.045 * step) }
    /// Active tab, selected row, input fields.
    public var selected: HexColor { background.lifted(0.075 * step, tint: 0.10, toward: accent) }
    public var border: HexColor { background.lifted(0.110 * step) }
    public var text: HexColor { foreground }
    public var dim: HexColor { foreground.blended(with: background, 0.32) }
    public var faint: HexColor { foreground.blended(with: background, 0.54) }
    /// Black or white, whichever reads better on the accent.
    public var accentForeground: HexColor {
        accent.contrast(with: .black) > accent.contrast(with: .white) ? .black : .white
    }
    public var danger: HexColor { ansi[1] }
    public var success: HexColor { ansi[2] }
    public var warning: HexColor { ansi[3] }
    public var info: HexColor { ansi[6] }
    public var isDark: Bool { background.luminance < 0.5 }
}

// MARK: Ghostty import

extension ThemeDefinition {
    /// Parses a Ghostty theme file (`background = 282a36`, `palette = 0=#21222c`, ...).
    public static func parseGhostty(name: String, text: String) -> ThemeDefinition? {
        var bg: HexColor?, fg: HexColor?, cursor: HexColor?, selection: HexColor?
        var palette: [Int: HexColor] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "background": bg = HexColor(string: value)
            case "foreground": fg = HexColor(string: value)
            case "cursor-color": cursor = HexColor(string: value)
            case "selection-background": selection = HexColor(string: value)
            case "palette":
                let parts = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let i = Int(parts[0]), (0..<16).contains(i), let c = HexColor(string: parts[1]) {
                    palette[i] = c
                }
            default: break
            }
        }
        guard let bg, let fg else { return nil }
        let fallback = (bg.luminance < 0.5 ? ThemeDefinition.panelyDark : .panelyLight).ansi
        let ansi = (0..<16).map { palette[$0] ?? fallback[$0] }
        return ThemeDefinition(
            name: name, background: bg, foreground: fg, cursor: cursor ?? fg,
            selection: selection ?? bg.mixed(with: fg, 0.25), accent: ansi[4], ansi: ansi
        )
    }
}

// MARK: Built-in themes

extension ThemeDefinition {
    private static func make(_ name: String, bg: UInt32, fg: UInt32, accent: UInt32, selection: UInt32,
                             ansi: [UInt32]) -> ThemeDefinition {
        ThemeDefinition(
            name: name, background: HexColor(hex: bg), foreground: HexColor(hex: fg),
            cursor: HexColor(hex: accent), selection: HexColor(hex: selection),
            accent: HexColor(hex: accent), ansi: ansi.map { HexColor(hex: $0) }
        )
    }

    /// Panely's own themes. The colors were generated in OKLCH: fixed hues for the ANSI colors,
    /// each moved in lightness until it reaches 4.5:1 contrast with the background.
    /// Regenerate with `python3 scripts/generate-themes.py` and paste its output here.
    public static let builtIn: [ThemeDefinition] = [
        make("Panely", bg: 0x191520, fg: 0xD9D5E3, accent: 0xB484E8, selection: 0x463658,
             ansi: [0x312D39, 0xEB827B, 0x67BB75, 0xC69F32, 0x70A6F5, 0xD086CE, 0x09BAC9, 0xBFBBC9,
                    0x666270, 0xFFABA3, 0x92D89B, 0xE2C06C, 0xA0C6FF, 0xEBAAE9, 0x5DD9E6, 0xD9D5E3]),
        make("Panely Light", bg: 0xF7F6FA, fg: 0x292333, accent: 0x7359CD, selection: 0xCEC9F5,
             ansi: [0x474253, 0xAF3C3A, 0x017F31, 0x826401, 0x2A67BD, 0x954394, 0x047781, 0xB0AFB3,
                    0x908E92, 0x8B2E2C, 0x006425, 0x674F01, 0x1F5197, 0x763475, 0x065E66, 0xD0CED3]),
        make("Panely Harbor", bg: 0x0D1B26, fg: 0xCBDAE3, accent: 0x04B4BB, selection: 0x0A4A4E,
             ansi: [0x253340, 0xE18889, 0x7CB675, 0xC79E4D, 0x70A9E8, 0xC58DCE, 0x35B9BF, 0xB2C0C9,
                    0x596A78, 0xFBACAC, 0xA2D49C, 0xE2BF7D, 0x99C8FE, 0xE1B0E8, 0x74D7DB, 0xCBDAE3]),
        make("Panely Ember", bg: 0x201712, fg: 0xE5D9C9, accent: 0xE48234, selection: 0x5A3820,
             ansi: [0x392F2A, 0xEA8471, 0x5ABC7E, 0xBFA233, 0x7BA3F6, 0xD584C6, 0x09B9D0, 0xCBBFB0,
                    0x71655E, 0xFEAC9C, 0x89D9A3, 0xDCC36C, 0xA7C4FE, 0xF0A9E2, 0x60D7ED, 0xE5D9C9]),
        make("Panely Moss", bg: 0x151E17, fg: 0xD5DAC8, accent: 0x77B06A, selection: 0x324C2C,
             ansi: [0x2D372F, 0xDC8C80, 0x73B785, 0xBBA357, 0x82A5E4, 0xCA8DC1, 0x4AB6C6, 0xBBC0AF,
                    0x636E64, 0xF6B0A5, 0x9BD4A9, 0xD8C384, 0xA6C5FC, 0xE5B0DD, 0x7ED4E2, 0xD5DAC8]),
        make("Panely Slate", bg: 0x1C1E21, fg: 0xDCDEE1, accent: 0x60A1F2, selection: 0x304866,
             ansi: [0x35373A, 0xE6857E, 0x6DB979, 0xC4A040, 0x74A6EF, 0xCD89CB, 0x17BAC8, 0xC2C4C7,
                    0x6B6D71, 0xFFABA3, 0x96D79F, 0xE0C174, 0xA0C6FF, 0xE9ADE6, 0x69D7E3, 0xDCDEE1]),
        make("Panely Midnight", bg: 0x0A0A0A, fg: 0xE8E8E8, accent: 0x7997FE, selection: 0x232D4D,
             ansi: [0x202020, 0xF47B74, 0x59BE6C, 0xCB9E07, 0x68A5FF, 0xD680D4, 0x09BAC9, 0xCECECE,
                    0x5D5D5D, 0xFEABA4, 0x88DB95, 0xE6BF5A, 0xA0C6FE, 0xF1A6EE, 0x3DDBEB, 0xE8E8E8]),
        make("Panely Dune", bg: 0xF7EFE2, fg: 0x392A1E, accent: 0xB74B22, selection: 0xECBDAC,
             ansi: [0x5A493D, 0xA7463B, 0x137D41, 0x7F6601, 0x3E66B3, 0x93498A, 0x087684, 0xB0A89B,
                    0x90887C, 0x85362D, 0x0C6332, 0x645003, 0x2F508F, 0x75386D, 0x055D69, 0xD0C8BB]),
        make("Panely Glacier", bg: 0xECF5FA, fg: 0x1B2A3A, accent: 0x0676A4, selection: 0xA7D3EE,
             ansi: [0x39495A, 0xA3484A, 0x377A39, 0x866302, 0x326AAC, 0x8A4E90, 0x02787E, 0xA5AEB3,
                    0x858E92, 0x823839, 0x2A612B, 0x6A4D01, 0x265489, 0x6D3D72, 0x035E63, 0xC5CED2]),
        make("Panely Paper", bg: 0xFCFCFC, fg: 0x161616, accent: 0x3B68DB, selection: 0xC1D4FD,
             ansi: [0x333333, 0xB33736, 0x017F31, 0x826401, 0x2466C3, 0x974096, 0x047781, 0xB4B4B4,
                    0x929292, 0x8F2A29, 0x036425, 0x674F00, 0x1A509C, 0x783178, 0x045E66, 0xD4D4D4])
    ]

    /// The default dark theme, and the fallback when a saved theme no longer exists.
    public static let panelyDark = builtIn[0]
    /// The default light theme.
    public static let panelyLight = builtIn[1]
}

// MARK: Catalog

public enum ThemeCatalog {
    /// "Dracula.conf" -> "Dracula". Only these two suffixes are stripped, because real theme names
    /// contain dots ("Hopscotch.256").
    public static func themeName(forFile file: String) -> String {
        for suffix in [".conf", ".theme"] where file.hasSuffix(suffix) && file.count > suffix.count {
            return String(file.dropLast(suffix.count))
        }
        return file
    }

    /// Reads every theme file in `directory`: `*.json` as JSON, anything else in Ghostty format.
    /// Unreadable or invalid files are skipped.
    public static func load(directory: URL) -> [ThemeDefinition] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        var themes: [ThemeDefinition] = []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let file = url.lastPathComponent
            guard !file.hasPrefix("."),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url) else { continue }
            if url.pathExtension.lowercased() == "json" {
                if let theme = try? JSONDecoder().decode(ThemeDefinition.self, from: data) { themes.append(theme) }
            } else if let theme = ThemeDefinition.parseGhostty(
                name: themeName(forFile: file), text: String(decoding: data, as: UTF8.self)
            ) {
                themes.append(theme)
            }
        }
        return themes
    }

    /// Later lists replace earlier themes of the same name. The two default themes come first.
    public static func merged(_ lists: [ThemeDefinition]...) -> [ThemeDefinition] {
        var byName: [String: ThemeDefinition] = [:]
        for theme in lists.joined() { byName[theme.name] = theme }
        return byName.values.sorted {
            let a = ["Panely", "Panely Light"].contains($0.name) ? 0 : 1
            let b = ["Panely", "Panely Light"].contains($1.name) ? 0 : 1
            if a != b { return a < b }
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }
}
