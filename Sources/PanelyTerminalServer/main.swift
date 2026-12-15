import Darwin
import Foundation
import PanelyCore

// Runs the shells for the Panely app so they keep running when the app quits.
// Usage: PanelyTerminalServer --socket <path> [--idle-exit <seconds>]

var socketPath: String?
var idleExit: TimeInterval? = 30
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--socket": socketPath = arguments.next()
    case "--idle-exit": idleExit = arguments.next().flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil }
    default: break
    }
}
guard let socketPath else {
    FileHandle.standardError.write(Data("usage: PanelyTerminalServer --socket <path> [--idle-exit <seconds>]\n".utf8))
    exit(64)
}

// Own session, so closing the app's terminal or process group never reaches the shells.
setsid()

let server = TerminalServer(socketPath: socketPath, idleExit: idleExit)
server.onStop = { exit(0) }
do {
    try server.start()
} catch TerminalServerError.alreadyRunning {
    exit(0)
} catch {
    FileHandle.standardError.write(Data("PanelyTerminalServer: \(error)\n".utf8))
    exit(1)
}
dispatchMain()
