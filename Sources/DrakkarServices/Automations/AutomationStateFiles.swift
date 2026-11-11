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
