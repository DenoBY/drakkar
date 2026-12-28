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
    package var question: CodexContinuation?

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
    package enum Record: String {
        case process = "pid"
        case window
        case program
        case skills
        case project
        case options
        case hooks
        /// The lines of the flow Codex did not take (``CodexFlowRefusals``).
        case refused
        case trustAskingProcess = "asking"
        /// The session to open the window again with; the tab renames the file before it stops the window.
        case reopen
    }

    package var folder: URL
    private var records: URL

    /// - Parameters:
    ///   - temporary: The system's temporary folder. The sandbox of an agent opens it, so only the sockets go there.
    ///   - support: The machine's folder of agents' files.
    package init(temporary: URL, support: URL) {
        folder = temporary.appending(path: "drakkar-codex", directoryHint: .isDirectory)
        records = support.appending(path: "codex/tabs", directoryHint: .isDirectory)
    }

    package func path(forPane agentID: String) -> String {
        file("\(Self.name(ofPane: agentID)).sock", in: folder)
    }

    package func path(of record: Record, ofPane agentID: String) -> String {
        file("\(Self.name(ofPane: agentID)).\(record.rawValue)", in: records)
    }

    private func file(_ name: String, in folder: URL) -> String {
        folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
    }

    private static func name(ofPane agentID: String) -> String {
        String(agentID.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16))
    }
}
