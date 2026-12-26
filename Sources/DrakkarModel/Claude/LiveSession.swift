#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A running Claude Code process from its registry file `~/.claude/sessions/<pid>.json`.
///
/// Claude Code keeps one file per live process. A file can outlive its process after a crash, so the host checks
/// that `pid` is still alive before trusting it.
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
    /// Where the session takes messages of the user's other sessions; older Claude Code versions do not write it.
    package var messagingSocketPath: String?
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
        messagingSocketPath: String? = nil,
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
        self.messagingSocketPath = messagingSocketPath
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
            messagingSocketPath: raw.messagingSocketPath,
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

    /// Reads `Fri Oct 16 23:25:00 2026` in UTC, the day of the month padded with a space below 10.
    package static func processStart(_ text: String) -> Date? {
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard fields.count == 5, weekdays.contains(String(fields[0])),
            let month = months.firstIndex(of: String(fields[1])).map({ $0 + 1 }),
            let day = Int(fields[2]), (1...31).contains(day),
            let year = Int(fields[4]), (1...9999).contains(year)
        else { return nil }
        let time = fields[3].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard time.count == 3, let hour = time[0], let minute = time[1], let second = time[2],
            (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second),
            day <= days(inMonth: month, of: year)
        else { return nil }
        let seconds = (daysSince1970(year: year, month: month, day: day) * 24 + hour) * 3600 + minute * 60 + second
        return Date(timeIntervalSince1970: Double(seconds))
    }

    private static let weekdays: Set<String> = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private static func days(inMonth month: Int, of year: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// The days from 1970-01-01 to a day of the proleptic Gregorian calendar.
    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        // Years start in March, so the leap day ends one.
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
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
        var messagingSocketPath: String?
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
            messagingSocketPath = file.lenient(String.self, "messagingSocketPath")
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
    package var presence: AgentPresence {
        let status: AgentPresence.Status =
            switch status {
            case .idle: .idle
            case .busy: .busy
            case .waiting: .waiting
            case .other: .unknown
            }
        return AgentPresence(
            pid: pid,
            sessionID: sessionID,
            status: status,
            statusUpdatedAt: statusUpdatedAt,
            name: name,
            address: messagingSocketPath.flatMap { $0.isEmpty ? nil : "uds:\($0)" }
        )
    }
}

/// A file of Claude Code that Drakkar could not read.
package enum SessionFileError: Error, Sendable, Hashable {
    /// Not JSON, or a required field is missing.
    case invalid
}
