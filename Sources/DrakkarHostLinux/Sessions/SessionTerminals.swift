import DrakkarHost
import DrakkarProtocol
import Logging

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The terminals of a server: each runs in a session of its own (`drakkar-host session`), which outlives the
/// daemon and the clients; the daemon passes a client's calls, output and input on to it.
struct SessionTerminals: HostTerminals {
    let folder: HostFolder
    let sessions: SessionSupervisor
    let logger: Logger

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        // A daemon that stops with its sessions starts none: one would outlive it.
        guard await !sessions.isEnding else { throw .refused(.stopping) }
        guard let id = SessionID(UUID().uuidString.lowercased()) else { throw .internal }
        let program = params.command ?? [TerminalEnvironment.loginShell, "-l"]
        guard !program.isEmpty else { throw .refused(.emptyCommand) }
        guard params.cwd?.hasPrefix("/") ?? true else { throw .refused(.relativeFolder) }
        let command = SessionCommand(id: id, cwd: params.cwd ?? folder.home, size: params.size, program: program)
        let environment = TerminalEnvironment.make(adding: params.environment, folder: folder)
        let process: pid_t
        do {
            process = try await SessionLauncher.start(command, environment: environment, logger: logger)
        } catch {
            logger.error("Session \(id) cannot be started: \(error)")
            throw .internal
        }
        // Until the session answers on its socket or its process ends: a machine under load starts it late. The limit
        // is only for a session that hangs before it answers, which nothing else would stop.
        let clock = ContinuousClock()
        let deadline = clock.now + Self.startLimit
        while await sessions.link(id) == nil {
            let running = POSIX.isRunning(process)
            await sessions.refresh()
            guard await sessions.link(id) == nil else { break }
            guard running else {
                logger.error("Session \(id) ended before it answered on its socket.")
                throw .internal
            }
            guard clock.now < deadline else {
                logger.error("Session \(id) did not answer within \(Self.startLimit); stopping it.")
                await Self.stop(process)
                throw .internal
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        // The daemon began to stop with its sessions while this one started, and may not have met it.
        if await sessions.isEnding {
            let params = TerminalSignalParams(sessionId: TerminalSessionID(rawValue: id.rawValue), signal: .kill)
            _ = try? await sessions.link(id)?.call(.terminalSignal, params)
            throw .refused(.stopping)
        }
        return .session(TerminalSessionID(rawValue: id.rawValue))
    }

    /// How long a session that runs may take to answer on its socket: far longer than a start under load.
    static let startLimit: Duration = .seconds(60)

    /// Stops a session that hangs: SIGTERM, then SIGKILL if it is still there.
    private static func stop(_ process: pid_t) async {
        kill(process, SIGTERM)
        guard await !ProcessEnd.wait(for: process, upTo: .seconds(2)) else { return }
        kill(process, SIGKILL)
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        let link = try await link(params.sessionId)
        let attachment = try await link.attach(params)
        return SessionFeed(
            link: link,
            session: params.sessionId,
            stream: attachment.stream,
            output: attachment.streams.inbound,
            input: input,
            sessionInput: attachment.streams.outbound
        )
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {
        _ = try await link(params.sessionId).call(.terminalResize, params)
    }

    func close(_ session: TerminalSessionID) async throws(HostError) {
        _ = try await link(session).call(.terminalClose, TerminalCloseParams(sessionId: session))
    }

    func list() async -> [TerminalSessionInfo] {
        await sessions.refresh()
        return await sessions.running
    }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {
        _ = try await link(params.sessionId).call(.terminalSignal, params)
    }

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        try await link(session).call(.terminalForeground, TerminalForegroundParams(sessionId: session))
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        _ = try await link(session)
        guard let id = SessionID(session.rawValue) else { throw .notFound }
        // The folder the supervisor removes with the session: a file anywhere else would stay.
        guard let files = sessions.files else { throw .refused(.notOnThisMachine) }
        do {
            let pastes = files + "/" + id.rawValue
            try HostFolder.makeDirectory(pastes)
            // A folder of its own for each paste: the names clients give repeat, image.png most of all.
            let paste = try Self.newFolder(in: pastes)
            let path = paste + "/" + PastedFileName.clean(name)
            try HostFolder.replaceFile(path, with: bytes)
            return path
        } catch {
            logger.error("A paste into session \(id) cannot be kept: \(error)")
            throw .internal
        }
    }

    /// Makes the next numbered folder in `folder`, `1`, `2` and on.
    private static func newFolder(in folder: String) throws(HostFolderError) -> String {
        var number = POSIX.names(in: folder).compactMap { Int($0) }.max() ?? 0
        while true {
            number += 1
            let path = folder + "/\(number)"
            if mkdir(path, 0o700) == 0 { return path }
            guard errno == EEXIST else { throw .unwritable(SystemError("mkdir", path: path)) }
        }
    }

    private func link(_ session: TerminalSessionID) async throws(HostError) -> SessionLink {
        guard let id = SessionID(session.rawValue) else { throw .notFound }
        if let link = await sessions.link(id) { return link }
        await sessions.refresh()
        guard let link = await sessions.link(id) else { throw .notFound }
        return link
    }
}

/// A client's attachment, passed through the daemon: the session's output stream becomes the feed, the
/// client's input goes on the daemon's stream to the session.
private final class SessionFeed: TerminalFeed {
    let chunks: AsyncStream<DataChunk>
    private let link: SessionLink
    private let session: TerminalSessionID
    private let stream: UInt32
    private let sessionInput: OutboundStream
    private let tasks: [Task<Void, Never>]

    init(
        link: SessionLink,
        session: TerminalSessionID,
        stream: UInt32,
        output: InboundStream,
        input: InboundStream,
        sessionInput: OutboundStream
    ) {
        self.link = link
        self.session = session
        self.stream = stream
        self.sessionInput = sessionInput
        let (chunks, continuation) = AsyncStream.makeStream(of: DataChunk.self)
        self.chunks = chunks
        tasks = [
            Task {
                // The client's queue on its connection drops when it falls behind, so taking a chunk here is
                // processing it.
                do {
                    for try await chunk in output {
                        continuation.yield(chunk)
                    }
                } catch {
                    // The session ended without its `end`: the feed ends all the same.
                }
                continuation.finish()
            },
            Task {
                var offset: UInt64 = 0
                do {
                    for try await chunk in input where !chunk.bytes.isEmpty {
                        try sessionInput.send(chunk.bytes, at: offset, flags: .input)
                        offset += UInt64(chunk.bytes.count)
                    }
                } catch {
                    // The client's connection or the session's ended: so does the input.
                }
            },
        ]
    }

    func resync() async {
        _ = try? await link.call(.sessionResync, SessionResyncParams(streamId: stream))
    }

    func detach() async {
        for task in tasks {
            task.cancel()
        }
        // The session's own detach ends its side of the input too; the end reaches a session of an older build.
        try? sessionInput.send([], at: 0, flags: [.input, .end])
        _ = try? await link.call(.terminalDetach, TerminalDetachParams(sessionId: session, streamId: stream))
    }
}

/// The environment of a terminal's program on a server: built here, not inherited from the daemon, with the
/// client's variables on top.
enum TerminalEnvironment {
    /// What a program of the user's needs of the daemon's own environment: who the user is, where its things
    /// are, and how to reach its systemd.
    static let kept = [
        "HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS",
    ]

    /// The environment as `NAME=value` entries.
    static func make(adding variables: [String: String], folder: HostFolder) -> [String] {
        var environment: [String: String] = [:]
        let own = ProcessInfo.processInfo.environment
        for name in kept {
            if let value = own[name] { environment[name] = value }
        }
        environment["PATH"] = environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        let terminfo = folder.path + "/support/terminfo"
        // The surface is Ghostty's: its terminfo comes with the host, as servers rarely have it.
        if FileManager.default.fileExists(atPath: terminfo + "/x/xterm-ghostty") {
            environment["TERM"] = "xterm-ghostty"
            environment["TERMINFO_DIRS"] = terminfo + ":"
        } else {
            environment["TERM"] = "xterm-256color"
        }
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "ghostty"
        for (name, value) in variables {
            environment[name] = value
        }
        return environment.map { "\($0.key)=\($0.value)" }.sorted()
    }

    /// The user's login shell, from the password database, else `/bin/sh`.
    static var loginShell: String {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return "/bin/sh" }
        let path = String(cString: shell)
        return path.hasPrefix("/") ? path : "/bin/sh"
    }
}

extension HostError.RefusalReason {
    /// `terminal.open` was given an empty command.
    static let emptyCommand = HostError.RefusalReason(rawValue: "emptyCommand")
    /// `terminal.open` was given a folder that is not an absolute path.
    static let relativeFolder = HostError.RefusalReason(rawValue: "relativeFolder")
}
