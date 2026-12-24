import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An automation as it moves to another machine: what `automation.export` reads on the machine it leaves and
/// `automation.import` writes on the one it goes to.
///
/// It carries the folder whole, `data/` too, its tick, its schedule's times, the version the user allowed and the
/// records of its runs. Its Inbox items stay on the machine it leaves, as that machine's history.
package struct AutomationPackage: Codable, Hashable, Sendable {
    /// The format this build writes and reads.
    package static let currentVersion = 1
    /// The most bytes of files a package carries: it goes whole in memory on both machines.
    package static let byteLimit = 64 << 20

    /// A file, by its path in the folder or the run's record.
    package struct File: Codable, Hashable, Sendable {
        package var path: String
        package var executable: Bool
        package var data: Data

        package init(path: String, executable: Bool = false, data: Data) {
            self.path = path
            self.executable = executable
            self.data = data
        }
    }

    /// The record of a run, the files of `automation-runs/<automation>/<run>/`.
    package struct Run: Codable, Hashable, Sendable {
        package var id: UUID
        package var files: [File]

        package init(id: UUID, files: [File]) {
            self.id = id
            self.files = files
        }
    }

    /// What the schedule counts from, as the scheduler there kept it.
    package struct Schedule: Codable, Hashable, Sendable {
        package var lastRun: Timestamp?
        package var since: Timestamp?

        package init(lastRun: Timestamp? = nil, since: Timestamp? = nil) {
            self.lastRun = lastRun
            self.since = since
        }
    }

    package var version: Int
    /// The folder's name.
    package var slug: String
    /// Every file of the folder, `automation.json`, `PROMPT.md`, `skills/` and `data/` among them, by path.
    package var files: [File]
    /// Whether it has its tick.
    package var enabled: Bool
    /// When it got its tick: its schedule counts firings from no earlier.
    package var enabledAt: Timestamp?
    package var schedule: Schedule
    /// The hash of the version the user allowed when the folder holds that version, `nil` otherwise: the machine it
    /// goes to records Allow only when what it got hashes the same.
    package var allowed: String?
    /// Its runs, newest first; past the byte limit the older ones come without their output.
    package var runs: [Run]
    /// What an agent asks to change of it, which waits for the user on the machine it goes to.
    package var request: AutomationChangeRequest?

    package init(
        slug: String,
        files: [File],
        enabled: Bool,
        enabledAt: Timestamp?,
        schedule: Schedule,
        allowed: String?,
        runs: [Run],
        request: AutomationChangeRequest? = nil,
        version: Int = AutomationPackage.currentVersion
    ) {
        self.version = version
        self.slug = slug
        self.files = files
        self.enabled = enabled
        self.enabledAt = enabledAt
        self.schedule = schedule
        self.allowed = allowed
        self.runs = runs
        self.request = request
    }

    /// The SHA-256 of the package, hex: what `automation.delete` checks the folder still holds.
    ///
    /// It hashes a text of its own, each field with its length, not the JSON: both machines get the same from the
    /// same package whatever their encoder writes.
    package var key: String {
        var fields: [(String, String)] = [("version", String(version)), ("slug", slug)]
        func add(_ files: [File]) {
            for file in files {
                fields += [
                    ("file", file.path), ("executable", file.executable ? "1" : "0"),
                    ("sha256", SHA256Digest.hex(of: file.data)),
                ]
            }
        }
        add(files)
        let moment = { (time: Timestamp?) in time.map { String($0.rawValue) } ?? "" }
        fields += [
            ("enabled", enabled ? "1" : "0"), ("enabledAt", moment(enabledAt)),
            ("lastRun", moment(schedule.lastRun)), ("since", moment(schedule.since)), ("allowed", allowed ?? ""),
        ]
        if let request { fields.append(("request", request.id.uuidString.lowercased())) }
        for run in runs {
            fields.append(("run", run.id.uuidString.lowercased()))
            add(run.files)
        }
        let text = fields.map { "\($0.0) \($0.1.utf8.count) \($0.1)\n" }.joined()
        return SHA256Digest.hex(of: Data(text.utf8))
    }

    /// The bytes of its files and its runs' files.
    package var byteCount: Int {
        files.reduce(0) { $0 + $1.data.count }
            + runs.reduce(0) { total, run in
                total + run.files.reduce(0) { $0 + $1.data.count }
            }
    }
}

/// What `automation.export` answers: the package, and its key for `automation.delete`.
package struct AutomationExport: Codable, Hashable, Sendable {
    package var package: AutomationPackage
    package var key: String

    package init(package: AutomationPackage) {
        self.package = package
        key = package.key
    }
}

/// What `automation.import` did.
package struct AutomationImport: Codable, Hashable, Sendable {
    /// The folder it went to: the package's own name.
    package var slug: String
    /// The key of the package as it came, which the client compares with the export's.
    package var key: String
    /// Whether Allow came with it; otherwise it waits for Allow on this machine.
    package var allowed: Bool

    package init(slug: String, key: String, allowed: Bool) {
        self.slug = slug
        self.key = key
        self.allowed = allowed
    }
}

/// Why a step of moving an automation between machines was refused: `HostError.automationMove`.
package enum AutomationMoveRefusal: Error, Codable, Hashable, Sendable {
    /// A run of it is under way, or an answer waits to go on with its session: the move waits for the end.
    case running
    /// Its Inbox asks a question nobody answered: answer or archive it first.
    case waitsForAnswer
    /// The machine has an automation in a folder of that name, or one with the same id, by its folder's name.
    case exists(slug: String)
    /// The package is not one this machine takes, for this reason.
    case invalidPackage(String)
    /// It changed after it was exported: export it again.
    case changed
    /// Its folder and its runs' records are more than a move carries.
    case tooLarge
}

extension AutomationMoveRefusal: UserFacingError {
    package var sentence: String {
        switch self {
        case .running: "It runs now. Move it when the run ends."
        case .waitsForAnswer: "It waits for an answer in the Inbox. Answer it, then move."
        case .exists(let slug): "The machine already has an automation in the folder \(slug)."
        case .invalidPackage(let reason): "The machine does not take the package: \(reason)."
        case .changed: "It changed while it moved. Try again."
        case .tooLarge: "It is too large to move (over \(AutomationPackage.byteLimit >> 20) MB of data)."
        }
    }
}
