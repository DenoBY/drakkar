import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of `lsp.*`: the language servers a host runs for its clients' editors, a server's stdio carried both ways
/// on one connection.
///
/// A call that reads the disk or starts a server names the project it serves: a path outside the project's places,
/// or a call without one, is refused.
package enum LanguageServerCall: Codable, Hashable, Sendable {
    /// Where the host keeps what its servers need, and which of `programs` it has: ``LanguageServerSearch``.
    case find(programs: [String])
    /// The root of the project `file` belongs to (``ProjectRoot``), found on the host's disk: ``LanguageServerRoot``.
    case projectRoot(file: String, repositoryRoot: String, markers: [String], project: String?)
    /// Whether the server of `language` for the project at `root` can find references across it, by what the host's
    /// disk holds: ``LanguageServerProjectIndex``.
    case projectIndex(language: String, root: String, project: String?)
    /// Starts a server: its stdout comes on the live stream the answer names, and the client's stream `input`, which
    /// opened the call, goes to its stdin, both under the connection's credits. The stream ends with the server's
    /// stdout; the client's `end` closes its stdin. The server is the connection's: it stops when the connection
    /// ends.
    case open(id: UUID, launch: LanguageServerLaunch, input: UInt32)
    /// Stops the server `id`: SIGTERM, then SIGKILL after a grace. What a server that ended wrote stays for `stderr`.
    case close(id: UUID)
    /// The last lines the server `id` wrote to stderr, waiting at most `waitMilliseconds` for it to close:
    /// ``LanguageServerErrors``.
    case stderr(id: UUID, waitMilliseconds: Int)

    /// The method's name.
    package var method: String {
        switch self {
        case .find: "lsp.find"
        case .projectRoot: "lsp.projectRoot"
        case .projectIndex: "lsp.projectIndex"
        case .open: "lsp.open"
        case .close: "lsp.close"
        case .stderr: "lsp.stderr"
        }
    }
}

/// What `lsp.projectRoot` found.
package struct LanguageServerRoot: Codable, Hashable, Sendable {
    package var root: String

    package init(root: String) {
        self.root = root
    }
}

/// What `lsp.projectIndex` found.
package struct LanguageServerProjectIndex: Codable, Hashable, Sendable {
    package var ready: Bool

    package init(ready: Bool) {
        self.ready = ready
    }
}

/// What `lsp.stderr` gave.
package struct LanguageServerErrors: Codable, Hashable, Sendable {
    /// Up to the last lines the server wrote, trimmed; empty when it wrote none or the host knows no such server.
    package var text: String

    package init(text: String) {
        self.text = text
    }
}

extension HostError.RefusalReason {
    /// `lsp.open` of a program that is not there, or that the host's user cannot run.
    package static let notInstalled = HostError.RefusalReason(rawValue: "notInstalled")
}
