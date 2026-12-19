#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The machine a project's language servers run on, as their client sees it: this Mac's host or a server's, the
/// same either way (`lsp.*`).
///
/// Paths are the machine's own: the client names documents by them, and the server answers with them. Each call
/// names the project it serves, and the machine refuses a path outside the project's places.
package protocol LanguageServerMachine: Sendable {
    /// Where the machine keeps what its servers need, and which of `programs` it has.
    ///
    /// - Parameter programs: Names looked up in the machine's `PATH`, or paths, with `~/` for its home.
    /// - Returns: Its home and caches, and the path of each program it has.
    /// - Throws: When the machine cannot be asked.
    func find(_ programs: [String]) async throws -> LanguageServerSearch

    /// The root of the project a file belongs to on the machine (``ProjectRoot``): the nearest folder with one of
    /// `markers`, never above `repositoryRoot`.
    ///
    /// - Parameters:
    ///   - file: An absolute path, a file's or a folder's.
    ///   - repositoryRoot: The repository the file is in; the answer when no marker is found.
    ///   - markers: Names of the files that mark a project's root.
    ///   - project: The root of the project whose places `file` and `repositoryRoot` lie in.
    /// - Returns: The absolute root.
    /// - Throws: When the machine cannot be asked, or a path is outside the project's places.
    func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String) async throws
        -> String

    /// Whether the server of `language` for the project at `root` can find references across its project, by what
    /// the machine's disk holds: sourcekit-lsp finds them only in the index a build writes.
    ///
    /// - Parameters:
    ///   - language: The registry language of the server.
    ///   - root: The absolute root of its project.
    ///   - project: The root of the project whose places `root` lies in.
    /// - Returns: Whether the server's answers about references are worth believing.
    /// - Throws: When the machine cannot be asked, or `root` is outside the project's places.
    func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool

    /// Starts a server, whose stdio the client then talks over.
    ///
    /// - Throws: When it cannot start, with the reason.
    func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel
}

/// What a machine told of its language servers' surroundings.
package struct LanguageServerSearch: Codable, Hashable, Sendable {
    /// The home of the machine's user: `${HOME}`.
    package var home: String
    /// The folder below which servers keep their index of a project: `${CACHE}` is in it.
    package var cacheFolder: String
    /// The process the servers are started by, for `initialize`: a server ends once it is gone. `nil` when the
    /// machine does not tell.
    package var processId: Int32?
    /// The absolute path of each program found, by the name it was asked by.
    package var programs: [String: String]

    package init(home: String, cacheFolder: String, processId: Int32?, programs: [String: String]) {
        self.home = home
        self.cacheFolder = cacheFolder
        self.processId = processId
        self.programs = programs
    }
}

/// A language server to start.
package struct LanguageServerLaunch: Codable, Hashable, Sendable {
    /// The absolute path of its program, as ``LanguageServerMachine/find(_:)`` found it.
    package var executable: String
    package var arguments: [String]
    /// The folder it runs in: its project's root.
    package var directory: String
    /// The root of the project the server serves, whose places `directory` lies in; `nil` from a client that does not
    /// tell, which the machine refuses.
    package var project: String?
    /// Variables on top of the environment the machine gives its programs.
    package var environment: [String: String]
    /// The registry language of the server, whose index the machine keeps under ``LanguageServerIndex``; `nil` from
    /// a client that does not tell.
    package var language: String?

    package init(
        executable: String,
        arguments: [String],
        directory: String,
        project: String,
        environment: [String: String],
        language: String? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.project = project
        self.environment = environment
        self.language = language
    }
}

/// Why a machine did not start a language server.
package enum LanguageServerStartFailure: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// Its program is not there, or the machine's user cannot run it.
    case notInstalled
    /// The folder it would run in is not there.
    case noFolder
    /// The machine is not connected.
    case unreachable
    /// The machine failed otherwise.
    case failed

    package var description: String {
        switch self {
        case .notInstalled: "the program is not there or cannot run"
        case .noFolder: "its project folder is not there"
        case .unreachable: "the machine is not connected"
        case .failed: "the machine could not start it"
        }
    }
}

/// The stdio of a running language server.
package protocol LanguageServerChannel: Sendable {
    /// What the server writes to stdout, in order; it ends when the server's output does.
    var output: AsyncStream<Data> { get }
    /// Queues bytes for the server's stdin without waiting; they reach it in call order.
    ///
    /// A server that cannot take them is gone, and ``output`` ends.
    func send(_ bytes: Data)
    /// Whether the server still runs.
    func isRunning() async -> Bool
    /// Stops the server: SIGTERM, then SIGKILL after a grace. Returns at once.
    func stop() async
    /// The last lines the server wrote to stderr, the best explanation of its end.
    ///
    /// - Parameter wait: How long to wait for the server's stderr to close.
    /// - Returns: The lines, trimmed; empty when there are none.
    func errorTail(waitingUpTo wait: Duration) async -> String
}
