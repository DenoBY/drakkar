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

/// The files of this Mac's automations that only the Mac has.
///
/// They are the logs of who told and saved what, the background program's lock and SSH's keys; the host keeps the
/// rest (`DrakkarHost/Automations`).
struct MacAutomationFiles: Sendable {
    let folder: AppSupportFolder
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
