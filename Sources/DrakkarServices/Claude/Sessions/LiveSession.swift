import DrakkarModel
import Foundation

/// A running Claude Code process from its registry file `~/.claude/sessions/<pid>.json`.
///
/// Claude Code keeps one file per live process. A file can outlive its process after a crash, so
/// `ClaudeSessionStore` checks that `pid` is still alive before trusting it.
package struct LiveSession: Sendable, Hashable {
    /// What the process is doing, as Claude Code reports it.
    package enum Status: Sendable, Hashable {
        case idle
        case busy
        /// Waiting for the user; `waitingFor` says on what.
        case waiting
        case other(String)

        init(_ raw: String?) {
            switch raw {
            case "idle", nil: self = .idle
            case "busy": self = .busy
            case "waiting": self = .waiting
            case let raw?: self = .other(raw)
            }
        }
    }

    /// How the process was started.
    package enum Kind: Sendable, Hashable {
        /// A `claude` in a terminal.
        case interactive
        /// A background session that `claude attach` can reach.
        case background
        case other(String)

        init(_ raw: String?) {
            switch raw {
            case "interactive", nil: self = .interactive
            case "bg": self = .background
            case let raw?: self = .other(raw)
            }
        }
    }

    package var pid: Int32
    package var sessionID: String
    package var cwd: URL?
    package var status: Status
    /// What the session waits for, such as a permission prompt; free text from Claude Code.
    package var waitingFor: String?
    package var kind: Kind
    /// Short name Claude Code gives the session, such as `drakkar-12`.
    package var name: String?
    package var entrypoint: String?
    /// Short id of a background session, for `claude attach`.
    package var jobID: String?
    package var startedAt: Date?
    package var updatedAt: Date?
    /// When ``status`` last changed; older Claude Code versions do not write it.
    package var statusUpdatedAt: Date?
    /// When the process started, from `procStart` (`ps -o lstart=` in UTC); tells the process
    /// that wrote the file from a later one that got its pid. `nil` when it is far from `startedAt`.
    package var processStart: Date?

    package init(
        pid: Int32,
        sessionID: String,
        cwd: URL? = nil,
        status: Status = .idle,
        waitingFor: String? = nil,
        kind: Kind = .interactive,
        name: String? = nil,
        entrypoint: String? = nil,
        jobID: String? = nil,
        startedAt: Date? = nil,
        updatedAt: Date? = nil,
        statusUpdatedAt: Date? = nil,
        processStart: Date? = nil
    ) {
        self.pid = pid
        self.sessionID = sessionID
        self.cwd = cwd
        self.status = status
        self.waitingFor = waitingFor
        self.kind = kind
        self.name = name
        self.entrypoint = entrypoint
        self.jobID = jobID
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.statusUpdatedAt = statusUpdatedAt
        self.processStart = processStart
    }

    /// Decodes a registry file.
    ///
    /// - Throws: `SessionFileError.invalid` when the data is not JSON with a pid and a session id.
    package init(json data: Data) throws(SessionFileError) {
        guard let raw = JSONDecoder.decodeLine(Raw.self, from: data), let pid = raw.pid, let sessionID = raw.sessionID
        else { throw .invalid }
        let startedAt = raw.startedAt.map(Self.date)
        var processStart = raw.procStart.flatMap(Self.processStart)
        // Written in another format or time zone than expected, it would turn a live claude into a
        // reused pid; the session's own start must be close to it.
        if let read = processStart, let startedAt, abs(read.timeIntervalSince(startedAt)) > Self.startTolerance {
            processStart = nil
        }
        self.init(
            pid: pid,
            sessionID: sessionID,
            cwd: raw.cwd.flatMap { URL(absolutePath: $0, isDirectory: true) },
            status: Status(raw.status),
            waitingFor: raw.waitingFor,
            kind: Kind(raw.kind),
            name: raw.name,
            entrypoint: raw.entrypoint,
            jobID: raw.jobID,
            startedAt: startedAt,
            updatedAt: raw.updatedAt.map(Self.date),
            statusUpdatedAt: raw.statusUpdatedAt.map(Self.date),
            processStart: processStart
        )
    }

    /// How far `procStart` may be from `startedAt`: Claude Code starts its session a few seconds after
    /// its process.
    private static let startTolerance: TimeInterval = 60

    /// Reads `Fri Oct 16 23:25:00 2026`, the day of the month padded with a space below 10.
    private static func processStart(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    private static func date(milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1000)
    }

    private struct Raw: Decodable {
        var pid: Int32?
        var sessionID: String?
        var cwd: String?
        var status: String?
        var waitingFor: String?
        var kind: String?
        var name: String?
        var entrypoint: String?
        var jobID: String?
        var startedAt: Double?
        var updatedAt: Double?
        var statusUpdatedAt: Double?
        var procStart: String?

        init(from decoder: any Decoder) throws {
            let file = try decoder.container(keyedBy: AnyKey.self)
            pid = file.lenient(Int32.self, "pid")
            sessionID = file.lenient(String.self, "sessionId")
            cwd = file.lenient(String.self, "cwd")
            status = file.lenient(String.self, "status")
            waitingFor = file.lenient(String.self, "waitingFor")
            kind = file.lenient(String.self, "kind")
            name = file.lenient(String.self, "name")
            entrypoint = file.lenient(String.self, "entrypoint")
            jobID = file.lenient(String.self, "jobId")
            startedAt = file.lenient(Double.self, "startedAt")
            updatedAt = file.lenient(Double.self, "updatedAt")
            statusUpdatedAt = file.lenient(Double.self, "statusUpdatedAt")
            procStart = file.lenient(String.self, "procStart")
        }
    }
}

extension LiveSession {
    /// The process as the general code sees it.
    var presence: AgentPresence {
        let status: AgentPresence.Status =
            switch status {
            case .idle: .idle
            case .busy: .busy
            case .waiting: .waiting
            case .other: .unknown
            }
        return AgentPresence(pid: pid, sessionID: sessionID, status: status, statusUpdatedAt: statusUpdatedAt)
    }
}

/// A file of Claude Code that Drakkar could not read.
package enum SessionFileError: Error, Sendable, Hashable {
    /// Not JSON, or a required field is missing.
    case invalid
}
