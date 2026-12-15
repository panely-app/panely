import AppKit
import PanelyCore

enum SettingsStore {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Panely/settings.toml")
    }

    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        return AppSettings(toml: String(decoding: data, as: UTF8.self))
    }

    static func save(_ settings: AppSettings) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? settings.toTOML().write(to: url, atomically: true, encoding: .utf8)
    }

    @MainActor
    static func openInEditor(_ settings: AppSettings) {
        if !FileManager.default.fileExists(atPath: url.path) { save(settings) }
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
