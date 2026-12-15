import Foundation

/// Builds the `ssh` command lines Panely uses. Background commands (git status and friends) share one
/// connection per host through ControlMaster and never prompt, so they need a key or ssh-agent;
/// the interactive command typed into a terminal tab is a plain `ssh` that may ask for anything.
public enum SSHCommand {
    /// Replaceable so tests can stand in for the real program.
    public static var executable = "/usr/bin/ssh"

    /// Host names and aliases only: nothing with spaces and nothing `ssh` could read as an option.
    public static func isValidHost(_ host: String) -> Bool {
        guard let first = host.first, first != "-", host.count <= 255 else { return false }
        return host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._@-:".contains($0)) }
    }

    /// Short, private and per user; a Unix socket path must stay under about 100 characters.
    public static var controlDirectory: String { "/tmp/panely-ssh-\(getuid())" }

    public static func prepareControlDirectory() {
        try? FileManager.default.createDirectory(
            atPath: controlDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }

    /// This Mac's own names, read once; a lookup can be slow.
    private static let localNames: [String] = {
        [ProcessInfo.processInfo.hostName, Host.current().name, Host.current().localizedName].compactMap { $0 }
    }()

    /// True when an OSC 7 `file://host/path` report names this Mac (or names nobody), so it came from the local
    /// shell and says nothing about a server's folder.
    public static func isThisMac(host: String?, localNames: [String]? = nil) -> Bool {
        guard let host, !host.isEmpty else { return true }
        func normal(_ name: String) -> String {
            var n = name.lowercased()
            if n.hasSuffix(".local") { n.removeLast(".local".count) }
            return n
        }
        let wanted = normal(host)
        return wanted == "localhost" || (localNames ?? Self.localNames).map(normal).contains(wanted)
    }

    public static func backgroundArguments(host: String, remoteCommand: String) -> [String] {
        [
            "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
            "-o", "ControlMaster=auto", "-o", "ControlPersist=120", "-o", "ControlPath=\(controlDirectory)/%C",
            "--", host, remoteCommand,
        ]
    }

    /// `cd` to a remote folder; a leading `~` is left for the remote shell to expand.
    public static func change(to path: String) -> String {
        if path == "~" { return "cd ~" }
        if path.hasPrefix("~/") { return "cd ~/" + ShellQuote.quote(String(path.dropFirst(2))) }
        return "cd " + ShellQuote.quote(path)
    }

    /// Runs git in `path` on the remote the way `GitRunner` does locally: no pager, no prompts, no optional locks.
    public static func gitCommand(args: [String], at path: String) -> String {
        change(to: path) + " && env LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 git --no-pager --literal-pathspecs "
            + args.map(ShellQuote.quote).joined(separator: " ")
    }

    /// Makes a bash on the server tell this app its folder after every command (OSC 7, the way local shells do), so the
    /// panels follow `cd` there too. Other shells ignore the variable.
    public static let reportDirectory = #"printf '\033]7;file://%s%s\007' "$HOSTNAME" "$PWD""#

    /// The line typed into a new tab's local shell: log in to `host`, go to `path` and start the login shell.
    /// `$SHELL` is left for the remote side to expand, and is written without `${}` so fish accepts it too.
    /// With `run`, that command goes first and the shell follows it, so the output stays on screen and the tab stays usable.
    public static func interactiveCommand(host: String, path: String, run: String? = nil) -> String {
        let first = run.map { " && " + $0 + ";" } ?? " &&"
        let shell = " exec env PROMPT_COMMAND=\(ShellQuote.quote(reportDirectory)) $SHELL -l"
        return "ssh -t -o ServerAliveInterval=30 -- \(ShellQuote.quote(host)) \(ShellQuote.quote(change(to: path) + first + shell))"
    }
}

public enum SSHConfig {
    /// Concrete host aliases from the text of an ssh config, in order. Wildcard and negated patterns are skipped.
    public static func hosts(in text: String) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard parts.count == 2, parts[0].lowercased() == "host" else { continue }
            let patterns = parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" })
            for pattern in patterns {
                if pattern.hasPrefix("#") { break } // the rest of the line is a comment
                let name = String(pattern).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !name.isEmpty, !name.contains(where: { "*?!".contains($0) }),
                      SSHCommand.isValidHost(name), seen.insert(name).inserted else { continue }
                result.append(name)
            }
        }
        return result
    }

    /// Hosts from `~/.ssh/config`; `Include`d files are not followed.
    public static func userHosts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let url = home.appendingPathComponent(".ssh/config")
        return (try? String(contentsOf: url, encoding: .utf8)).map(hosts(in:)) ?? []
    }
}
