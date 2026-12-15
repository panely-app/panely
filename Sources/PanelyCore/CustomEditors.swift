import Foundation

/// The editors a person added to "Open With" themselves, kept as a comma-separated list of bundle IDs.
public enum CustomEditors {
    public static func parse(_ stored: String) -> [String] {
        var seen = Set<String>()
        return stored.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Adds `bundleID` at the end, unless it is already in the list.
    public static func adding(_ bundleID: String, to stored: String) -> String {
        let list = parse(stored)
        return (list.contains(bundleID) ? list : list + [bundleID]).joined(separator: ",")
    }

    public static func removing(_ bundleID: String, from stored: String) -> String {
        parse(stored).filter { $0 != bundleID }.joined(separator: ",")
    }
}
