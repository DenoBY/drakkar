// The `terminal.*` calls, the same for the host inside the app and a server's: the app's host hands the surface
// a command to run itself, a server's runs the terminal in a session of its own that the surface attaches to.

/// The id of a terminal session on a host: 1 to 36 lowercase letters, digits and `-`, a lowercase UUID.
package struct TerminalSessionID: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package var description: String { rawValue }
}

/// A terminal's size in cells.
package struct TerminalSize: Codable, Hashable, Sendable {
    package var cols: UInt16
    package var rows: UInt16

    package init(cols: UInt16, rows: UInt16) {
        self.cols = cols
        self.rows = rows
    }
}

/// The params of `terminal.open`.
package struct TerminalOpenParams: Codable, Hashable, Sendable {
    /// The folder the program starts in, `nil` for the home folder.
    package var cwd: String?
    /// The program and its arguments, `nil` for the user's login shell.
    package var command: [String]?
    /// The program as a command line for a shell, which a surface of this Mac runs (``DirectLaunch/commandLine``).
    ///
    /// `nil` for the user's login shell. A session runs ``command``.
    package var commandLine: String?
    /// Variables the program gets on top of the host's own for a terminal.
    package var environment: [String: String]
    /// The size of the surface that shows it.
    package var size: TerminalSize
    /// The pane and its workspace, for an agent its shell may run; `nil` for a terminal of no pane.
    package var placement: AgentPlacement?

    package init(
        cwd: String?,
        command: [String]?,
        commandLine: String? = nil,
        environment: [String: String],
        size: TerminalSize,
        placement: AgentPlacement? = nil
    ) {
        self.cwd = cwd
        self.command = command
        self.commandLine = commandLine
        self.environment = environment
        self.size = size
        self.placement = placement
    }
}

/// How the surface gets the terminal `terminal.open` made.
package enum TerminalLaunch: Codable, Hashable, Sendable {
    /// The surface runs the program itself, as for a terminal of this Mac.
    case direct(DirectLaunch)
    /// The program runs in a session of the host's, which the surface attaches to with `terminal.attach`.
    case session(TerminalSessionID)
}

/// A program the surface runs itself.
package struct DirectLaunch: Codable, Hashable, Sendable {
    /// The program and its arguments, `nil` for the user's login shell.
    package var command: [String]?
    /// The program as the surface's shell runs it, every word quoted; `nil` for the user's login shell, or from a
    /// host that sends only ``command``.
    package var commandLine: String?
    package var environment: [String: String]
    package var cwd: String?

    package init(command: [String]?, commandLine: String? = nil, environment: [String: String], cwd: String?) {
        self.command = command
        self.commandLine = commandLine
        self.environment = environment
        self.cwd = cwd
    }
}

/// The params of `terminal.attach`.
package struct TerminalAttachParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    /// Where the client's screen is, `nil` for a client with nothing on screen.
    ///
    /// The epoch and the offset after the last byte it wrote: a session that still holds the bytes after it
    /// goes on from there; otherwise it sends a snapshot of a new epoch.
    package var resume: TerminalPosition?
    /// The size of the client's surface, which the session takes before its snapshot.
    package var size: TerminalSize
    /// The client's stream its input goes on, flagged `input`.
    package var inputStream: UInt32
    /// Only for a client without tabs, on a host with ``Capability/terminalTail``; a screen may come before them.
    package var historyRows: Int?

    package init(
        sessionId: TerminalSessionID,
        resume: TerminalPosition?,
        size: TerminalSize,
        inputStream: UInt32,
        historyRows: Int? = nil
    ) {
        self.sessionId = sessionId
        self.resume = resume
        self.size = size
        self.inputStream = inputStream
        self.historyRows = historyRows
    }
}

/// A point in a session's output: the epoch of the snapshot a client's screen started from and an offset in the
/// bytes the program wrote.
package struct TerminalPosition: Codable, Hashable, Sendable {
    package var epoch: UInt32
    package var offset: UInt64

    package init(epoch: UInt32, offset: UInt64) {
        self.epoch = epoch
        self.offset = offset
    }
}

/// The answer of `terminal.attach`: the stream the session's output comes on.
///
/// Its DATA carries the session's epoch and the offset of its first byte in the program's output. A chunk
/// flagged `snapshot` is a screen of a new epoch, the program's output going on from its offset, and starts with
/// the reset it needs: a client writes it as it comes, and no more DATA of the older epoch. The stream ends with the
/// session.
package struct TerminalAttachment: Codable, Hashable, Sendable, OpensStream {
    package var streamId: UInt32

    package init(streamId: UInt32) {
        self.streamId = streamId
    }
}

/// The params of `terminal.detach`.
package struct TerminalDetachParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    /// The stream `terminal.attach` answered with.
    package var streamId: UInt32

    package init(sessionId: TerminalSessionID, streamId: UInt32) {
        self.sessionId = sessionId
        self.streamId = streamId
    }
}

/// The params of `terminal.resize`.
package struct TerminalResizeParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var size: TerminalSize
    package var control: UInt32?

    package init(sessionId: TerminalSessionID, size: TerminalSize, control: UInt32? = nil) {
        self.sessionId = sessionId
        self.size = size
        self.control = control
    }
}

/// The params of `terminal.close`.
package struct TerminalCloseParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID

    package init(sessionId: TerminalSessionID) {
        self.sessionId = sessionId
    }
}

/// A session `terminal.list` names.
package struct TerminalSessionInfo: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var startedAt: Timestamp

    package init(sessionId: TerminalSessionID, startedAt: Timestamp) {
        self.sessionId = sessionId
        self.startedAt = startedAt
    }
}

/// A signal `terminal.signal` sends.
package enum TerminalSignal: String, Codable, Hashable, Sendable {
    case hangup
    case interrupt
    case terminate
    case kill
}

/// The params of `terminal.signal`.
package struct TerminalSignalParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var signal: TerminalSignal

    package init(sessionId: TerminalSessionID, signal: TerminalSignal) {
        self.sessionId = sessionId
        self.signal = signal
    }
}

/// The params of `terminal.foreground`.
package struct TerminalForegroundParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID

    package init(sessionId: TerminalSessionID) {
        self.sessionId = sessionId
    }
}

/// What runs in front of a session's terminal, which "Close the pane?" names.
package enum TerminalForeground: Codable, Hashable, Sendable {
    /// Nothing but the session's own program: a shell at its prompt, or a program the session started itself.
    case prompt
    /// Another program, which the session's shell started: closing the terminal stops it.
    case program(TerminalProgram)
}

/// A program in front of a session's terminal.
package struct TerminalProgram: Codable, Hashable, Sendable {
    /// Its process on the host.
    package var pid: Int32
    /// Its arguments, its name first; empty when the host cannot read them.
    package var arguments: [String]

    package init(pid: Int32, arguments: [String]) {
        self.pid = pid
        self.arguments = arguments
    }
}

/// The params of `terminal.paste.upload`: a file for the session's program, such as a pasted image.
package struct TerminalPasteParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    /// The file's name, such as `image.png`.
    ///
    /// The host keeps letters, digits, `.`, `_`, `-` and `+` and makes the rest `_`, so the path pastes as one word.
    package var name: String
    /// The client's stream the file's bytes go up on.
    package var upload: UInt32

    package init(sessionId: TerminalSessionID, name: String, upload: UInt32) {
        self.sessionId = sessionId
        self.name = name
        self.upload = upload
    }
}

/// The answer of `terminal.paste.upload`.
package struct TerminalPaste: Codable, Hashable, Sendable {
    /// Where the file is on the host, a path the client pastes into the terminal.
    package var path: String

    package init(path: String) {
        self.path = path
    }

    /// The largest file a session takes.
    package static let limit = 64 << 20
}

extension RPCMethod where Params == TerminalOpenParams, Result == TerminalLaunch {
    /// Makes a terminal: a command the surface runs, or a session it attaches to.
    package static var terminalOpen: Self { Self("terminal.open", changesState: true) }
}

extension RPCMethod where Params == TerminalAttachParams, Result == TerminalAttachment {
    /// Attaches to a session: its output comes on the answer's stream, the client's input goes on its own.
    package static var terminalAttach: Self { Self("terminal.attach", changesState: false) }
}

extension RPCMethod where Params == TerminalDetachParams, Result == Empty {
    /// Stops a stream of `terminal.attach`; the session runs on.
    package static var terminalDetach: Self { Self("terminal.detach", changesState: false) }
}

extension RPCMethod where Params == TerminalResizeParams, Result == Empty {
    /// Gives a session the size of the client's surface.
    package static var terminalResize: Self { Self("terminal.resize", changesState: false) }
}

extension RPCMethod where Params == TerminalCloseParams, Result == Empty {
    /// Ends a session as closing a terminal does: SIGHUP to the program's group.
    package static var terminalClose: Self { Self("terminal.close", changesState: true) }
}

extension RPCMethod where Params == Empty, Result == [TerminalSessionInfo] {
    /// The host's running sessions.
    package static var terminalList: Self { Self("terminal.list", changesState: false) }
}

extension RPCMethod where Params == TerminalSignalParams, Result == Empty {
    /// Sends a signal to the program in front of a session's terminal and to the session's own program; an interrupt,
    /// as ^C, only to the one in front.
    package static var terminalSignal: Self { Self("terminal.signal", changesState: true) }
}

extension RPCMethod where Params == TerminalForegroundParams, Result == TerminalForeground {
    /// What runs in front of a session's terminal.
    package static var terminalForeground: Self { Self("terminal.foreground", changesState: false) }
}

extension RPCMethod where Params == TerminalPasteParams, Result == TerminalPaste {
    /// Puts a file into the session's folder on the host, for the client to paste its path.
    package static var terminalPasteUpload: Self { Self("terminal.paste.upload", changesState: true) }
}

extension HostError.RefusalReason {
    /// An upload or an answer is larger than the call takes.
    package static let tooLarge = HostError.RefusalReason(rawValue: "tooLarge")
}

extension HostError.RefusalReason {
    /// The machine of this host does not do it yet, such as a folder watch on a Linux host.
    package static let notOnThisMachine = HostError.RefusalReason(rawValue: "notOnThisMachine")
}
