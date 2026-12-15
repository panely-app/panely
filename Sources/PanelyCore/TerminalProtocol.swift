import Foundation

/// Wire format between the app and the terminal server: `[type: u8][length: u32 big endian][payload]`.
public enum TerminalFrameType: UInt8, Sendable {
    // Client to server
    case open = 1          // JSON OpenRequest: create the session or attach to it
    case input = 2         // raw bytes for the shell
    case resize = 3        // cols u16, rows u16
    case kill = 4          // end the session this connection is attached to
    case list = 5          // ask for all sessions
    case killSession = 6   // JSON SessionRef: end any session by id
    case shutdown = 7      // end every session and stop the server
    case probeAccess = 8   // ask which protected folders the server may read
    case version = 9       // ask which build the server is
    // Server to client
    case opened = 101      // JSON OpenedReply
    case output = 102      // raw terminal output (the replay arrives as output frames too)
    case exited = 103      // i32 exit status; the session is gone
    case sessions = 104    // JSON [SessionInfo]
    case failure = 105     // UTF-8 message
    case live = 106        // the replay is complete; everything after this is new output
    case access = 107      // JSON AccessReport
    case build = 108       // JSON ServerBuild
}

public struct OpenRequest: Codable, Equatable, Sendable {
    public var id: String
    public var cwd: String
    public var shell: String
    public var cols: Int
    public var rows: Int
    /// "KEY=value" entries for a new session; an attached session keeps its own.
    public var environment: [String]

    public init(id: String, cwd: String, shell: String, cols: Int, rows: Int, environment: [String] = []) {
        self.id = id; self.cwd = cwd; self.shell = shell; self.cols = cols; self.rows = rows
        self.environment = environment
    }
}

public struct OpenedReply: Codable, Equatable, Sendable {
    public var pid: Int32
    /// false when the session was already running and this connection re-attached to it.
    public var created: Bool
}

public struct SessionRef: Codable, Equatable, Sendable {
    public var id: String
    public init(id: String) { self.id = id }
}

/// Which program the server was started from, so an app can tell when it is running an older build.
public struct ServerBuild: Codable, Equatable, Sendable {
    public static let protocolVersion = 1

    public var executable: String
    /// Modification time (seconds since 1970) of the executable when the server started.
    public var modified: Double
    public var protocolVersion: Int

    public init(executable: String, modified: Double, protocolVersion: Int = ServerBuild.protocolVersion) {
        self.executable = executable; self.modified = modified; self.protocolVersion = protocolVersion
    }

    /// The build of the program running right now.
    public static func current() -> ServerBuild {
        let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return ServerBuild(executable: path, modified: modificationTime(of: path) ?? 0)
    }

    public static func modificationTime(of path: String) -> Double? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970
    }

    /// True when the executable on disk is a different or newer build than the one this server runs.
    public func isOutdated(comparedTo executablePath: String) -> Bool {
        if protocolVersion != Self.protocolVersion { return true }
        if (executable as NSString).standardizingPath != (executablePath as NSString).standardizingPath { return true }
        guard let onDisk = Self.modificationTime(of: executablePath) else { return false }
        return onDisk > modified + 1
    }
}

/// Which protected folders the server (and so every shell in it) is allowed to read.
public struct AccessReport: Codable, Equatable, Sendable {
    public var documents: Bool
    public var desktop: Bool
    public var downloads: Bool

    public init(documents: Bool, desktop: Bool, downloads: Bool) {
        self.documents = documents; self.desktop = desktop; self.downloads = downloads
    }

    public var allGranted: Bool { documents && desktop && downloads }

    /// Reads each folder the way a shell would; macOS refuses without the right privacy permission.
    public static func probe(home: String = NSHomeDirectory()) -> AccessReport {
        func readable(_ name: String) -> Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: (home as NSString).appendingPathComponent(name))) != nil
        }
        return AccessReport(documents: readable("Documents"), desktop: readable("Desktop"), downloads: readable("Downloads"))
    }
}

public struct SessionInfo: Codable, Equatable, Sendable {
    public var id: String
    public var pid: Int32
    public var cwd: String
}

public enum TerminalFrame {
    public static let maxPayload = 4 * 1024 * 1024

    public static func encode(_ type: TerminalFrameType, _ payload: Data = Data()) -> Data {
        var data = Data([type.rawValue])
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    public static func encode<T: Encodable>(_ type: TerminalFrameType, json value: T) -> Data {
        encode(type, (try? JSONEncoder().encode(value)) ?? Data())
    }

    public static func resizePayload(cols: Int, rows: Int) -> Data {
        var data = Data()
        for value in [cols, rows] {
            var v = UInt16(clamping: value).bigEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func parseResize(_ payload: Data) -> (cols: Int, rows: Int)? {
        guard payload.count == 4 else { return nil }
        let b = [UInt8](payload)
        return (Int(b[0]) << 8 | Int(b[1]), Int(b[2]) << 8 | Int(b[3]))
    }
}

/// Splits a byte stream into frames. Unknown types are dropped; an oversized length marks the stream corrupt.
public struct TerminalFrameParser {
    private var buffer = Data()
    public private(set) var isCorrupt = false

    public init() {}

    public mutating func append(_ data: Data) -> [(type: TerminalFrameType, payload: Data)] {
        guard !isCorrupt else { return [] }
        buffer.append(data)
        var frames: [(TerminalFrameType, Data)] = []
        while buffer.count >= 5 {
            let base = buffer.startIndex
            let length = buffer[(base + 1)...(base + 4)].reduce(0) { Int($0) << 8 | Int($1) }
            guard length <= TerminalFrame.maxPayload else { isCorrupt = true; buffer = Data(); break }
            guard buffer.count >= 5 + length else { break }
            let raw = buffer[base]
            let payload = Data(buffer[(base + 5)..<(base + 5 + length)])
            buffer.removeSubrange(base..<(base + 5 + length))
            if let type = TerminalFrameType(rawValue: raw) { frames.append((type, payload)) }
        }
        return frames
    }
}
