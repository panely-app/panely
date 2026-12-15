import Foundation

/// Finds what Xcode should open for a project folder: its workspace, or failing that its project.
/// Opening the bare folder would make Xcode treat it as a Swift package or ask what to do.
public enum XcodeProjectLocator {
    /// Folders never worth searching: dependencies, build output and tool caches.
    private static let skipped: Set<String> = ["Pods", "node_modules", "build", "DerivedData", "Carthage", "vendor", "Library"]
    /// Bundles that are directories on disk but not places to look inside.
    private static let packageExtensions: Set<String> = [
        "xcodeproj", "xcworkspace", "app", "framework", "xcframework", "xcassets", "bundle", "playground", "xcarchive",
    ]
    private static let maxFolders = 400

    /// Searches `folder`, then the folders directly in it, and so on down to `maxDepth`, and stops at the first
    /// level that has one. There a workspace wins over a project; between equals, the one named like the folder
    /// wins, then the first alphabetically. CocoaPods' own `Pods.xcodeproj` is never chosen.
    public static func find(in folder: URL, maxDepth: Int = 2) -> URL? {
        let manager = FileManager.default
        let wanted = folder.lastPathComponent.lowercased()
        var level = [folder]
        var visited = 0
        for depth in 0...maxDepth {
            var workspaces: [URL] = [], projects: [URL] = [], next: [URL] = []
            for directory in level {
                visited += 1
                guard visited <= maxFolders,
                      let entries = try? manager.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
                      ) else { continue }
                for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let name = entry.lastPathComponent
                    switch entry.pathExtension {
                    case "xcworkspace": workspaces.append(entry)
                    case "xcodeproj": if name != "Pods.xcodeproj" { projects.append(entry) }
                    case let ext where packageExtensions.contains(ext): break
                    default: if depth < maxDepth, !skipped.contains(name) { next.append(entry) }
                    }
                }
            }
            for group in [workspaces, projects] where !group.isEmpty {
                let sorted = group.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                return sorted.first { $0.deletingPathExtension().lastPathComponent.lowercased() == wanted } ?? sorted[0]
            }
            level = next.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return nil
    }
}
