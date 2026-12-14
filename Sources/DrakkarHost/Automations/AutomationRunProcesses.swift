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
/// takes the lock after it settles only what it could not. A machine without these runs each run in the scheduler's
/// own process, as the Mac does.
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
    static func write(_ context: AutomationRunContext, to file: URL) throws(AutomationStoreError) {
        let data: Data
        do {
            data = try coder.encoder.encode(context)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        try AutomationDisk.write(data, to: file, mode: 0o600)
    }

    /// - Returns: The context, `nil` when the file is gone or does not read.
    static func read(_ file: URL) -> AutomationRunContext? {
        guard let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: 16 << 20)
        else { return nil }
        return try? coder.decoder.decode(AutomationRunContext.self, from: data)
    }

    /// Dates as they are, to the fraction: the process counts its limit from the run's start.
    private static let coder = AutomationRunFileCoder()
}

/// The Inbox items a run's process wrote and left for a scheduler to tell of, version 1:
/// `{"items": ["<item id>", …]}` in `automation-run-notices/<run>.json`.
///
/// One process writes each file once; the scheduler that tells of it removes it, at the process's end or at its own
/// start: a run that ended while no daemon ran is told of by the next.
struct AutomationRunNotices: Codable, Sendable, Hashable {
    var items: [UUID]

    static func write(_ notices: AutomationRunNotices, to file: URL) throws(AutomationStoreError) {
        let data: Data
        do {
            data = try coder.encoder.encode(notices)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        try AutomationDisk.write(data, to: file, mode: 0o600)
    }

    /// - Returns: The notices, `nil` when the file is gone or does not read.
    static func read(_ file: URL) -> AutomationRunNotices? {
        guard let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: 1 << 20)
        else { return nil }
        return try? coder.decoder.decode(AutomationRunNotices.self, from: data)
    }

    private static let coder = AutomationRunFileCoder()
}

/// The JSON of the files of runs' processes.
private struct AutomationRunFileCoder: Sendable {
    var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    var decoder: JSONDecoder { JSONDecoder() }
}
