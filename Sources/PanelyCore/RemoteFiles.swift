import Foundation

/// Lists a folder on a server over ssh, for the Files panel of a server project.
public enum RemoteFiles {
    public struct Entry: Equatable, Sendable {
        public let path: String
        public let name: String
        public let isDirectory: Bool
    }

    public struct Listing: Equatable, Sendable {
        /// The folder as the server resolves it (`~` becomes `/root`), which the entries' paths start with.
        public let folder: String
        public let entries: [Entry]
    }

    /// Prints the folder's real path, then its entries one per line, folders marked with a trailing `/`.
    /// `-L` follows links, so a link to a folder counts as one; the names are sorted by the caller.
    public static func listCommand(path: String, showHidden: Bool) -> String {
        SSHCommand.change(to: path) + " && pwd && ls -1\(showHidden ? "A" : "")pL"
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// nil when the output is not a listing at all (no folder line).
    public static func parse(_ output: String) -> Listing? {
        var lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let folder = lines.first, folder.hasPrefix("/") else { return nil }
        lines.removeFirst()
        let entries = lines.compactMap { line -> Entry? in
            guard !line.isEmpty else { return nil }
            let isDirectory = line.hasSuffix("/")
            let name = isDirectory ? String(line.dropLast()) : line
            guard !name.isEmpty else { return nil }
            return Entry(path: join(folder, name), name: name, isDirectory: isDirectory)
        }
        return Listing(folder: folder, entries: entries)
    }

    public static func list(host: String, path: String, showHidden: Bool, timeout: TimeInterval = 20) throws -> Listing {
        guard SSHCommand.isValidHost(host) else { throw GitError("“\(host)” is not a valid SSH host") }
        SSHCommand.prepareControlDirectory()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHCommand.executable)
        process.arguments = SSHCommand.backgroundArguments(host: host, remoteCommand: listCommand(path: path, showHidden: showHidden))
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let out = Pipe(), err = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { throw GitError("Could not start ssh: \(error.localizedDescription)") }

        // Both pipes are drained on their own threads so neither can fill up and stall ssh.
        let group = DispatchGroup()
        final class Box: @unchecked Sendable { var data = Data() }
        let stdout = Box(), stderr = Box()
        for (pipe, box) in [(out, stdout), (err, stderr)] {
            group.enter()
            DispatchQueue.global().async {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }
        let timedOut = Box()
        let killer = DispatchWorkItem { if process.isRunning { timedOut.data = Data([1]); process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        group.wait()

        if !timedOut.data.isEmpty { throw GitError("The server did not answer within \(Int(timeout)) seconds") }
        guard process.terminationStatus == 0, let listing = parse(String(decoding: stdout.data, as: UTF8.self)) else {
            let message = String(decoding: stderr.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message.isEmpty ? "Could not list \(path) on \(host)" : message)
        }
        return listing
    }
}
