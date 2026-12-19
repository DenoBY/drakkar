import DrakkarLocalFiles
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

/// How the last call of each connection went on a server, kept in this machine's own folder: the daemon's gateway and
/// the gateway of each automation run, a process of its own, write it, and the daemon tells its clients through the
/// `connections` topic.
///
/// A write holds a `flock` on a file beside it, so two processes that note calls at once do not drop one another's.
package struct ServerConnectionCalls: Sendable {
    /// The folder of the journal in the machine's state folder.
    package static let folderName = "connection-calls"
    private static let fileName = "calls.json"
    private static let lockName = ".lock"
    /// How many times a write tries the lock, 10 ms apart, before it goes on without it.
    private static let lockAttempts = 100

    /// The folder, which holds nothing else.
    package let folder: URL
    private let log: DrakkarLog

    /// Takes the journal in `folder`, the machine's own state folder.
    package init(inMachineFolder folder: URL, log: DrakkarLog) {
        self.folder = folder.appending(path: Self.folderName, directoryHint: .isDirectory)
        self.log = log
    }

    /// The journal's file.
    package var url: URL {
        folder.appending(path: Self.fileName, directoryHint: .notDirectory)
    }

    var file: VersionedFile<[String: ConnectionCallRecord]> {
        VersionedFile(
            url: url,
            versions: Versions.self,
            stamp: .implied,
            mode: 0o600,
            coding: VersionedFileCoding(pretty: false, sortedKeys: true, escapesSlashes: true)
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

    /// The last call of each connection, by name; empty when the file is missing or unreadable.
    package func records() -> [String: ConnectionCallRecord] {
        switch file.read() {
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

    /// Notes how a call of `connection` went; a broken journal is set aside first, and one that does not read is left
    /// as it is.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - failure: Why it did not reach it, `nil` when it did; its words hold no secret's value.
    ///   - caller: Who called, such as `claude in shop`.
    ///   - at: When it ended.
    package func note(_ connection: String, failure: ConnectionFailure?, caller: String?, at: Date = Date()) async {
        let lock = await takeLock()
        defer { release(lock) }
        let file = file
        do throws(VersionedFileError) {
            var records = try file.contentToChange() ?? [:]
            let before = records
            records[connection] = ConnectionCallRecord.after(
                records[connection],
                at: at,
                failure: failure,
                caller: caller
            )
            guard records != before else { return }
            try file.write(records)
        } catch {
            log.error("The journal of connection calls can't be written", detail: error.sentence)
        }
    }

    /// Takes the lock without blocking a thread; after a second without it the write goes on, as a program holding
    /// it that long is not one of Drakkar's.
    private func takeLock() async -> Int32? {
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let path = folder.appending(path: Self.lockName, directoryHint: .notDirectory).path(percentEncoded: false)
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        for _ in 0..<Self.lockAttempts {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            try? await Task.sleep(for: .milliseconds(10))
        }
        close(descriptor)
        return nil
    }

    private func release(_ descriptor: Int32?) {
        guard let descriptor else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// True for a change of the journal itself, not of its lock or of a file on its way in.
    package func isJournal(_ event: FileEvent) -> Bool {
        event.path.hasSuffix("/" + Self.fileName) || event.flags.contains(.mustRescan)
    }
}
