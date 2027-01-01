import DrakkarModel
import DrakkarProtocol

/// The terminals of the machine a host runs on: a Mac's surfaces run their programs themselves, a server runs
/// each in a session of its own.
package protocol HostTerminals: Sendable {
    /// Makes a terminal.
    ///
    /// - Returns: A command the surface runs, or the session it attaches to.
    /// - Throws: `HostError` when the machine cannot start it.
    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch

    /// Attaches a client to a session.
    ///
    /// - Parameters:
    ///   - params: The session, where the client's screen is, and its size.
    ///   - input: The client's input stream, flagged `input`.
    /// - Returns: The session's output for the client.
    /// - Throws: `HostError.notFound` for a session that does not run.
    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed

    /// Gives a session the size of the client's surface.
    ///
    /// - Throws: `HostError.notFound` for a session that does not run.
    func resize(_ params: TerminalResizeParams) async throws(HostError)

    /// Ends a session: SIGHUP to its program's group.
    ///
    /// - Throws: `HostError.notFound` for a session that does not run.
    func close(_ session: TerminalSessionID) async throws(HostError)

    /// The sessions that run.
    func list() async -> [TerminalSessionInfo]

    /// Sends a signal to the program in front of a session's terminal and to the session's own program.
    ///
    /// - Throws: `HostError.notFound` for a session that does not run.
    func signal(_ params: TerminalSignalParams) async throws(HostError)

    /// What runs in front of a session's terminal.
    ///
    /// - Throws: `HostError.notFound` for a session that does not run.
    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground

    /// Keeps a file for the session's program to read.
    ///
    /// - Parameters:
    ///   - bytes: The file's contents.
    ///   - name: The name the client gave it.
    ///   - session: The session.
    /// - Returns: The file's path on the host.
    /// - Throws: `HostError.notFound` for a session that does not run, `internal` when the file cannot be written.
    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String

    var pastes: PastedFiles? { get }

    /// `nil` where the machine makes no copies: only clients that attach to its sessions see its agents' terminals.
    func source(of session: TerminalSessionID) -> (any TerminalSource)?
}

extension HostTerminals {
    package var pastes: PastedFiles? { nil }

    package func source(of session: TerminalSessionID) -> (any TerminalSource)? { nil }
}

/// A session's output for one attached client.
package protocol TerminalFeed: Sendable {
    /// The chunks as the session numbers them, epoch and offset; they finish after the one flagged `end`, when
    /// the session ends, or once the feed is detached.
    var chunks: AsyncStream<DataChunk> { get }

    /// The most of a snapshot to send before the client's connection has taken it, for a feed that keeps the rest
    /// meanwhile; `nil` for one whose chunks go out as they come.
    var partBytes: Int? { get }

    func goes(on stream: UInt32)

    /// Asks for a snapshot of a new epoch: the client's queue dropped output it was behind on.
    func resync() async

    /// Stops the output; the session runs on.
    func detach() async
}

extension TerminalFeed {
    package var partBytes: Int? { nil }

    package func goes(on stream: UInt32) {}
}

/// The terminals of a host whose surfaces run their programs themselves, as this Mac's do: `terminal.open`
/// hands back the command, and there is no session to attach to.
package struct DirectTerminals: HostTerminals {
    package let pastes: PastedFiles?
    private let sources: @Sendable (TerminalSessionID) -> (any TerminalSource)?

    package init(
        pastes: PastedFiles? = nil,
        source: @escaping @Sendable (TerminalSessionID) -> (any TerminalSource)? = { _ in nil }
    ) {
        self.pastes = pastes
        sources = source
    }

    package func source(of session: TerminalSessionID) -> (any TerminalSource)? { sources(session) }

    package func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        .direct(
            DirectLaunch(
                command: params.command,
                commandLine: params.commandLine,
                environment: params.environment,
                cwd: params.cwd
            )
        )
    }

    package func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError)
        -> any TerminalFeed
    {
        throw .notFound
    }

    package func resize(_ params: TerminalResizeParams) async throws(HostError) {
        throw .notFound
    }

    package func close(_ session: TerminalSessionID) async throws(HostError) {
        throw .notFound
    }

    package func list() async -> [TerminalSessionInfo] {
        []
    }

    package func signal(_ params: TerminalSignalParams) async throws(HostError) {
        throw sources(params.sessionId) == nil ? .notFound : .refused(.notOnThisMachine)
    }

    package func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    package func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        guard sources(session) != nil, let pastes else { throw .notFound }
        do {
            return try pastes.keep(bytes, named: name)
        } catch let refusal as HostError {
            throw refusal
        } catch {
            DrakkarLog(.terminal).error("A file pasted into a terminal cannot be kept", error: error)
            throw .internal
        }
    }
}
