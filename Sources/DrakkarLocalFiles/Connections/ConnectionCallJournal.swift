import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// How the last call of each connection went on this machine: the gateway of its panes' agents and the gateway of each
/// automation run, a process of its own, write it; the machine's connections read it for the user.
///
/// A write holds a `flock` on a file beside it, so two processes that note calls at once do not drop one another's;
/// one that waits for it holds no thread.
package struct ConnectionCallJournal: Sendable {
    /// Far longer than a write, which holds the lock for one read and one write of a small file.
    private static let waitLimit = Duration.seconds(10)

    package let file: URL
    private let lock: URL
    private let dates: VersionedFileCoding.Dates
    private let log: DrakkarLog

    /// Takes the journal kept in `file`, whose writes hold the `flock` of `lock`, its `dates` written as this machine's
    /// always were.
    package init(file: URL, lock: URL, dates: VersionedFileCoding.Dates, log: DrakkarLog) {
        self.file = file
        self.lock = lock
        self.dates = dates
        self.log = log
    }

    /// The last call of each connection, by name; empty when the file is missing or unreadable.
    package func records() -> [String: ConnectionCallRecord] {
        switch stored.read() {
        case .missing:
            return [:]
        case .content(let records, _):
            return records
        case .unreadable(let reason):
            log.error("The journal of connection calls can't be read", detail: reason)
        case .newer(let version), .older(let version):
            log.error("The journal of connection calls is of version \(version), not 1; left as it is")
        case .broken(let error):
            log.error("The journal of connection calls can't be read", error: error)
        }
        return [:]
    }

    /// Notes how a call of `connection` went.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - failure: Why it did not reach it, `nil` when it did; its words hold no secret's value.
    ///   - caller: Who called, such as `claude in radar-reports`.
    ///   - at: When it ended.
    package func note(_ connection: String, failure: ConnectionFailure?, caller: String?, at: Date = Date()) async {
        await change { records in
            records[connection] = ConnectionCallRecord.after(
                records[connection],
                at: at,
                failure: failure,
                caller: caller
            )
        }
    }

    /// Notes a call another machine made, unless the journal holds one that ended later: its news may come late.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - failure: Why it did not reach it, `nil` when it did.
    ///   - caller: Who called, such as `claude in shop on HardBox`.
    ///   - at: When it ended.
    /// - Returns: The record the journal holds of `connection` after it, `nil` when the call was older news.
    @discardableResult
    package func merge(
        _ connection: String,
        failure: ConnectionFailure?,
        caller: String?,
        at: Date
    ) async -> ConnectionCallRecord? {
        var kept: ConnectionCallRecord?
        // The file keeps whole seconds: news brought again must compare equal to what it left.
        let at = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down))
        await change { records in
            guard records[connection].map({ $0.at < at }) ?? true else { return }
            let record = ConnectionCallRecord.after(records[connection], at: at, failure: failure, caller: caller)
            records[connection] = record
            kept = record
        }
        return kept
    }

    /// Forgets the calls of `connection`, as it is deleted.
    package func forget(_ connection: String) async {
        await change { records in records[connection] = nil }
    }

    /// Keeps the calls of renamed connections under their new names.
    package func rename(_ renames: [(from: String, to: String)]) async {
        await change { records in
            for rename in renames {
                records[rename.to] = records.removeValue(forKey: rename.from)
            }
        }
    }

    /// Changes the journal under its lock; a broken file is set aside first, and one that does not read is left as it
    /// is.
    private func change(_ edit: (inout [String: ConnectionCallRecord]) -> Void) async {
        let path = lock.path(percentEncoded: false)
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            log.error("The journal of connection calls can't be locked", detail: String(cString: strerror(errno)))
            return
        }
        defer { close(descriptor) }
        guard await Self.lock(descriptor) else {
            log.error("The journal of connection calls stayed locked, a call is not noted")
            return
        }
        defer { flock(descriptor, LOCK_UN) }
        let stored = stored
        do throws(VersionedFileError) {
            var records = try stored.contentToChange() ?? [:]
            let before = records
            edit(&records)
            guard records != before else { return }
            try stored.write(records)
        } catch {
            log.error("The journal of connection calls can't be written", error: error)
        }
    }

    /// Returns whether it took the lock before ``waitLimit`` or the task's cancellation.
    private static func lock(_ descriptor: Int32) async -> Bool {
        let deadline = ContinuousClock.now + waitLimit
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// The file: version 1, which it does not state, owner only, on one line with keys sorted.
    package var stored: VersionedFile<[String: ConnectionCallRecord]> {
        VersionedFile(
            url: file,
            versions: Versions.self,
            stamp: .implied,
            mode: 0o600,
            coding: VersionedFileCoding(pretty: false, sortedKeys: true, escapesSlashes: true, dates: dates)
        )
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}
