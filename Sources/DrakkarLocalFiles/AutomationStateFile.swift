import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One small JSON file of a machine's automation state, `{"version": 1, …}`, as both the app and the host read and
/// write it.
///
/// Each file is read fresh on every use and written by one process only, or under its ``FileLock`` where several
/// write it, so a write from one process has nothing of another's to lose.
package struct AutomationStateFile<Value: Codable & Sendable>: Sendable {
    package let url: URL
    package let versions: any DataFileVersions.Type
    /// What the file holds before anything was written to it.
    package let empty: Value

    package init(url: URL, versions: any DataFileVersions.Type, empty: Value) {
        self.url = url
        self.versions = versions
        self.empty = empty
    }

    // The process's umask decides its mode: these files hold no secret.
    package var stored: VersionedFile<Value> {
        VersionedFile(url: url, versions: versions, coding: VersionedFileCoding.readable.dates(.iso8601))
    }

    /// The file's value; a missing, unreadable, newer or older file gives the empty one, an older one left where it is
    /// for a writer to set aside (``VersionedFile/readLeavingOlder()``).
    ///
    /// Losing any of this only asks again: nothing is allowed or ticked, and the schedule counts from now.
    package func read(log: DrakkarLog = .silent) -> Value {
        let found = stored.readLeavingOlder()
        self.log(found, to: log)
        return found.content ?? empty
    }

    /// Changes the value and writes it in one step; only a writer sets an older file aside
    /// (``VersionedFile/update(from:_:)``).
    ///
    /// A broken file is set aside first, so it can still be fixed by hand; a newer or unreadable one is left as it is.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func update(log: DrakkarLog = .silent, _ change: (inout Value) -> Void) throws(AutomationStoreError) {
        do throws(VersionedFileError) {
            try stored.update(from: empty) { value throws(VersionedFileError) in change(&value) }
        } catch {
            log.error("Automation state not written", error: error, context: url.lastPathComponent)
            throw .writeFailed(path: url.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    /// Changes the value as ``update(log:_:)`` does, holding the file's ``FileLock``: for a file several processes
    /// write.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`, also when the task is cancelled while it waits for the lock.
    package func updateHoldingLock(
        log: DrakkarLog = .silent,
        _ change: (inout Value) -> Void
    ) async throws(AutomationStoreError) {
        let cancelled = AutomationStoreError.writeFailed(path: url.path(percentEncoded: false), reason: "cancelled")
        try await FileLock.holding(url, cancelled: cancelled) { () throws(AutomationStoreError) in
            try update(log: log, change)
        }
    }

    private func log(_ found: VersionedFile<Value>.Found, to log: DrakkarLog) {
        switch found {
        case .missing, .content:
            return
        case .newer(let version), .older(let version):
            log.error("Automation state of another version", detail: "\(url.lastPathComponent): \(version)")
        case .unreadable(let reason):
            log.error("Unreadable automation state", detail: "\(url.lastPathComponent): \(reason)")
        case .broken(let error):
            log.error("Unreadable automation state", error: error, context: url.lastPathComponent)
        }
    }
}

/// Which version of each automation the user was already told changed.
///
/// The scheduler writes its own file and banners only while no window is there; the window's side writes its own and
/// tells while it is there.
package struct AutomationChangeLog: AutomationToldLog {
    private let program: AutomationStateFile<AutomationChangeNotices>
    private let app: AutomationStateFile<AutomationChangeNotices>
    private let log: DrakkarLog

    /// Takes the files in the data folder `folder`, telling `log` of a file that does not read or write.
    package init(folder: URL, log: DrakkarLog = .silent) {
        let files = SharedAutomationFiles(folder: folder)
        program = files.changeNotices
        app = files.appChangeNotices
        self.log = log
    }

    /// Whether the window told of `hash` of the automation.
    package func toldByApp(_ id: UUID, hash: String) -> Bool {
        app.read(log: log)[id] == hash
    }

    /// Whether the scheduler, which banners only while no window is there, took note of `hash` of the automation.
    package func toldByProgram(_ id: UUID, hash: String) -> Bool {
        program.read(log: log)[id] == hash
    }

    /// Notes that the window told of `hash` of the automation.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func noteToldByApp(_ id: UUID, hash: String) throws(AutomationStoreError) {
        try app.update(log: log) { $0[id] = hash }
    }
}
