import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Runs each run of a machine's automations in a process of its own, which outlives the scheduler that started it:
/// the daemon of a server gives way to a newer one, or stops, while its runs go on, and the next daemon follows them.
///
/// The process (``AutomationRunSupervisor``) holds the run's lock for its life and settles the run itself; whoever
/// takes the lock after it settles only what it could not. A machine without these (`runProcesses` of
/// `AutomationRunnerParts` is `nil`) runs each run in the scheduler's own process, so the run ends with it: enough
/// where no newer daemon takes over from the scheduler.
package protocol AutomationRunProcesses: Sendable {
    /// Starts the process of a run whose record and start file are written.
    ///
    /// - Throws: Why no process could be started.
    func start(_ run: UUID) async throws(AutomationRunStartFailure)

    /// Takes the run when no process of it lives, so its holder settles what the run left.
    ///
    /// - Returns: The hold; `nil` while the run's process lives.
    func claim(_ run: UUID) async -> AutomationRunClaim?

    /// Waits for the run's process to end, then takes the run as ``claim(_:)`` does.
    func claimAtEnd(_ run: UUID) async -> AutomationRunClaim

    /// Asks the run's process to stop, as the user's Stop: it records the run stopped.
    func stop(_ run: UUID)
}

/// Why a run's process could not be started.
package struct AutomationRunStartFailure: Error, Sendable, UserFacingError, CustomStringConvertible {
    package var description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// The hold on a run whose process ended: whoever has it settles the run, and lets it go once that is written.
package struct AutomationRunClaim: Sendable {
    private let letGo: @Sendable () -> Void

    /// - Parameter release: Lets the run go.
    package init(release: @escaping @Sendable () -> Void) {
        letGo = release
    }

    /// A hold on a run nothing else could take, such as one whose files are gone.
    package static let free = AutomationRunClaim {}

    /// Lets the run go.
    package func release() {
        letGo()
    }
}

/// The files of a run's process in a host's data folder, for the machine's side of ``AutomationRunProcesses``.
package enum AutomationRunProcessFiles {
    /// The lock the run's process holds for its life, its pid written in it as a decimal line.
    package static func lock(of run: UUID, inDataFolder folder: URL) -> URL {
        AutomationPlaces(folder: folder).runLock(of: run)
    }
}

/// The start file of a run in a process of its own: what the run starts from, written by the scheduler of the same
/// build as the process it starts.
enum AutomationRunStart {
    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static func write(_ context: AutomationRunContext, to file: URL) throws(AutomationStoreError) {
        try AutomationDisk.write(
            context,
            to: AutomationRecordFile.at(file, versions: Versions.self, coding: runFileCoding)
        )
    }

    /// - Returns: The context, `nil` when the file is gone or does not read.
    static func read(_ file: URL) -> AutomationRunContext? {
        guard let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: 16 << 20)
        else { return nil }
        let stored: VersionedFile<AutomationRunContext> = AutomationRecordFile.at(
            file,
            versions: Versions.self,
            coding: runFileCoding
        )
        return stored.settlingOlder(stored.decode(data)).content
    }
}

/// The Inbox items a run's process wrote and left for a scheduler to tell of, version 1 which the file does not state:
/// `{"items": ["<item id>", …]}` in `automation-run-notices/<run>.json`.
///
/// One process writes each file once; the scheduler that tells of it removes it, at the process's end or at its own
/// start: a run that ended while no daemon ran is told of by the next.
struct AutomationRunNotices: Codable, Sendable, Hashable {
    var items: [UUID]

    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static func write(_ notices: AutomationRunNotices, to file: URL) throws(AutomationStoreError) {
        try AutomationDisk.write(notices, to: stored(file))
    }

    /// - Returns: The notices, `nil` when the file is gone or does not read.
    static func read(_ file: URL) -> AutomationRunNotices? {
        guard let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: 1 << 20)
        else { return nil }
        let versioned = stored(file)
        return versioned.settlingOlder(versioned.decode(data)).content
    }

    private static func stored(_ file: URL) -> VersionedFile<AutomationRunNotices> {
        AutomationRecordFile.at(file, versions: Versions.self, coding: runFileCoding, inElementFolder: true)
    }
}

/// The layout of the files of runs' processes: one line, keys sorted, dates as they are, to the fraction: the process
/// counts its limit from the run's start.
let runFileCoding = VersionedFileCoding(
    pretty: false,
    sortedKeys: true,
    escapesSlashes: false,
    dates: .secondsSince2001
)
