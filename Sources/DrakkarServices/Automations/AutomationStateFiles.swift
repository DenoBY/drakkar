import DrakkarLocalFiles
import DrakkarModel
import Foundation

private let stateLog = DrakkarLog(.automations)

/// One small JSON file of this Mac's automation state, with a single writer, `{"version": 1, …}`: the same files and
/// layout as the host's `AutomationStateFile`.
///
/// Each file is read fresh on every use and written by one process only, so a write from one process has
/// nothing of the other's to lose.
struct AutomationStateFile<Value: Codable & Sendable>: Sendable {
    /// Version of the files' layout; a file from a newer Drakkar is not read nor written over.
    static var currentVersion: Int { 1 }

    let url: URL
    /// What the file holds before anything was written to it.
    let empty: Value

    private var stored: VersionedFile<Value> {
        VersionedFile(url: url, version: Self.currentVersion, coding: VersionedFileCoding.readable.dates(.iso8601))
    }

    /// The file's value; a missing, unreadable or newer file gives the empty one.
    ///
    /// Losing any of this only asks again: nothing is allowed or ticked, and the schedule counts from now.
    func read() -> Value {
        let found = stored.read()
        log(found)
        return found.content ?? empty
    }

    /// Changes the value and writes it atomically.
    ///
    /// A broken file is set aside first, so it can still be fixed by hand; a newer or unreadable one is left as it is.
    ///
    /// - Throws: `PersistenceError.writeFailed`, `.unsupportedVersion`, `.readFailed`.
    func update(_ change: (inout Value) -> Void) throws(PersistenceError) {
        let file = stored
        let found = file.read()
        log(found)
        let path = url.path(percentEncoded: false)
        var value = empty
        switch found {
        case .content(let content, _):
            value = content
        case .missing:
            break
        case .broken:
            _ = file.setAside()
        case .newer(let version), .older(let version):
            throw .unsupportedVersion(path: path, version: version)
        case .unreadable(let reason):
            throw .readFailed(path: path, reason: reason)
        }
        change(&value)
        do throws(VersionedFileError) {
            try file.write(value)
        } catch {
            throw .writeFailed(path: path, reason: error.sentence)
        }
    }

    private func log(_ found: VersionedFile<Value>.Found) {
        switch found {
        case .missing, .content:
            return
        case .newer(let version), .older(let version):
            stateLog.error("Automation state of another version", detail: "\(url.lastPathComponent): \(version)")
        case .unreadable(let reason):
            stateLog.error("Unreadable automation state", detail: "\(url.lastPathComponent): \(reason)")
        case .broken(let error):
            stateLog.error("Unreadable automation state", detail: "\(url.lastPathComponent): \(error)")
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
