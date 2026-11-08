import DrakkarModel
import Foundation
import os

private let stateLog = Logger(subsystem: "dev.drakkar", category: "automations")

/// One small JSON file of this Mac's automation state, with a single writer.
///
/// Each file is read fresh on every use and written by one process only, so a write from one process has
/// nothing of the other's to lose.
struct AutomationStateFile<Value: Codable & Sendable>: Sendable {
    let url: URL
    /// What the file holds before anything was written to it.
    let empty: Value

    /// The file's value; a missing or unreadable file gives the empty one.
    ///
    /// Losing any of this only asks again: nothing is allowed or ticked, and the schedule counts from now.
    func read() -> Value {
        readStored() ?? empty
    }

    /// Changes the value and writes it atomically.
    ///
    /// An unreadable file is set aside first, so it can still be fixed by hand.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func update(_ change: (inout Value) -> Void) throws(PersistenceError) {
        var value = empty
        if let stored = readStored() {
            value = stored
        } else if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            _ = JSONFile.setAside(url)
        }
        change(&value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
        try JSONFile.write(data, to: url)
    }

    private func readStored() -> Value? {
        do {
            guard let data = try JSONFile.read(url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Value.self, from: data)
        } catch {
            stateLog.error(
                "Unreadable automation state: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return nil
        }
    }
}

/// What `automation-approvals.json` holds: the app's record of what the user allowed.
///
/// It lives outside the automations' folders on purpose: whatever can write a file of a folder, an agent's
/// own tools included, must not be able to allow that folder.
struct AutomationApprovals: Codable, Sendable {
    /// The one version of a folder that may run, and what it held, to name what changes next.
    struct Allowed: Codable, Sendable, Hashable {
        struct File: Codable, Sendable, Hashable {
            var path: String
            var executable: Bool
            var digest: String
        }

        var hash: String
        /// The folder it was allowed in, which tells it from a copy with the same `id`; it allows nothing by itself.
        var slug: String
        var files: [File]
        var runs: [AutomationRunItem]
    }

    var version = 1
    /// By the automation's id in lowercase.
    ///
    /// One version each: an older one does not become allowed by coming back.
    var approved: [String: Allowed] = [:]

    subscript(id: UUID) -> Allowed? {
        get { approved[id.uuidString.lowercased()] }
        set { approved[id.uuidString.lowercased()] = newValue }
    }
}

/// What `automation-enabled.json` holds: the ticks in the list, written by the app.
struct AutomationTicks: Codable, Sendable {
    var version = 1
    /// The ticked automations by id in lowercase, sorted; one not listed, a new one included, is unticked.
    var enabled: [String] = []
    /// When each ticked automation got its tick, by id in lowercase: a schedule counts firings from no earlier.
    var tickedAt: [String: Date]?

    private enum CodingKeys: String, CodingKey {
        case version, enabled
        case tickedAt = "ticked_at"
    }

    func contains(_ id: UUID) -> Bool {
        enabled.contains(id.uuidString.lowercased())
    }

    /// When `id` got its tick; `nil` when it has none or has it from before this was kept.
    func moment(of id: UUID) -> Date? {
        tickedAt?[id.uuidString.lowercased()]
    }

    mutating func set(_ isEnabled: Bool, for id: UUID, at now: Date) {
        let key = id.uuidString.lowercased()
        let wasEnabled = enabled.contains(key)
        enabled.removeAll { $0 == key }
        if isEnabled {
            enabled.append(key)
            enabled.sort()
            // A second save of the same tick must not put off a firing that is already due.
            if !wasEnabled { tickedAt = (tickedAt ?? [:]).merging([key: now]) { _, new in new } }
        } else {
            tickedAt?[key] = nil
        }
    }
}

/// What `automation-schedule.json` holds: the times the background program keeps.
struct AutomationScheduleTimes: Codable, Sendable {
    struct Times: Codable, Sendable, Hashable {
        var lastRun: Date?
        var since: Date?

        private enum CodingKeys: String, CodingKey {
            case lastRun = "last_run"
            case since
        }
    }

    var version = 1
    /// By the automation's id in lowercase.
    var automations: [String: Times] = [:]

    subscript(id: UUID) -> Times {
        get { automations[id.uuidString.lowercased()] ?? Times() }
        set { automations[id.uuidString.lowercased()] = newValue }
    }
}

/// Where automations are kept in Drakkar's Application Support folder.
struct AutomationPlaces: Sendable {
    /// Name of the folder that holds a folder per automation.
    static let folderName = "automations"

    let folder: AppSupportFolder

    /// `<AppSupport>/automations/`.
    var root: URL {
        folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    /// The folder of the automation `slug`.
    func automation(_ slug: String) -> URL {
        root.appending(path: slug, directoryHint: .isDirectory)
    }

    /// The ticks, written only by the app.
    var ticks: AutomationStateFile<AutomationTicks> {
        AutomationStateFile(url: folder.file("automation-enabled.json"), empty: AutomationTicks())
    }

    /// The approvals, written only by the app.
    var approvals: AutomationStateFile<AutomationApprovals> {
        AutomationStateFile(url: folder.file("automation-approvals.json"), empty: AutomationApprovals())
    }

    /// The times, written only by the background program.
    var schedule: AutomationStateFile<AutomationScheduleTimes> {
        AutomationStateFile(url: folder.file("automation-schedule.json"), empty: AutomationScheduleTimes())
    }
}

extension AutomationStoreError {
    init(_ error: PersistenceError) {
        switch error {
        case .readFailed(let path, let reason), .writeFailed(let path, let reason), .invalidData(let path, let reason):
            self = .writeFailed(path: path, reason: reason)
        case .unsupportedVersion(let path, let version):
            self = .writeFailed(path: path, reason: "written by a newer Drakkar, version \(version)")
        }
    }
}
