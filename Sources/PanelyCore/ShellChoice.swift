import Foundation

public enum ShellChoice {
    /// The shell to start: the one chosen in settings if it exists, otherwise $SHELL, otherwise zsh.
    public static func resolve(
        setting: String, environment: [String: String],
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String {
        let chosen = setting.trimmingCharacters(in: .whitespaces)
        if !chosen.isEmpty, isExecutable(chosen) { return chosen }
        if let system = environment["SHELL"], isExecutable(system) { return system }
        return "/bin/zsh"
    }

    /// Absolute shell paths listed in /etc/shells (comments and blanks skipped).
    public static func installed(etcShells text: String, isExecutable: (String) -> Bool = {
        FileManager.default.isExecutableFile(atPath: $0)
    }) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") && isExecutable($0) }
    }
}
