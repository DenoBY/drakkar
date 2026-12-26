#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a start of Codex in a tab needs besides its program.
package struct CodexLaunchFiles: Sendable, Hashable {
    /// Runs the tab's server and its window together.
    package var tab: URL
    package var sockets: CodexSockets

    package init(tab: URL, sockets: CodexSockets) {
        self.tab = tab
        self.sockets = sockets
    }
}

/// Where the servers of Codex tabs listen: one socket per pane in an owner-only folder.
///
/// The path of a socket is at most 103 bytes on macOS, so the names are short and the folder is the system's own
/// temporary one.
package struct CodexSockets: Sendable, Hashable {
    package var folder: URL

    package init(temporary: URL) {
        folder = temporary.appending(path: "drakkar-codex", directoryHint: .isDirectory)
    }

    package func path(forPane agentID: String) -> String {
        let name = agentID.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16)
        return folder.appending(path: "\(name).sock", directoryHint: .notDirectory).path(percentEncoded: false)
    }

    /// The file beside a socket that holds the pid of its server.
    package static func processFile(of socket: String) -> String { socket + ".pid" }

    /// The file beside a socket that holds the path of the Codex its tab runs.
    package static func programFile(of socket: String) -> String { socket + ".program" }

    /// The file beside a socket that lists the skill folders of its tab, one per line.
    package static func skillsFile(of socket: String) -> String { socket + ".skills" }
}
