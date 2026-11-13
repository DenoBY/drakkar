import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The teardowns Delete readied for trashed worktrees, kept in the host's data folder: a purge runs a record's
/// teardown only when it is one of these.
///
/// A trash record lies beside the worktrees, where the repository's code and agents can write; what runs
/// in a login shell is decided by the user's own files only. Each entry is the SHA-256 of the record's
/// file, trashed folder, project and teardown, keyed by the record's file. The file
/// (`trash-teardowns.json`, 0600) is read once, on first use; without a file the ledger is in memory only.
package final class TrashTeardownLedger: Sendable {
    package static let fileName = "trash-teardowns.json"

    private struct Kept {
        var digests: [String: String] = [:]
        var isLoaded = false
    }

    /// What the digest covers.
    private struct Fingerprinted: Encodable {
        let recordFile: String
        let trashedFolder: String
        let projectRoot: String
        let teardown: TrashedWorktree.Teardown
    }

    private let file: URL?
    private let log: any HostLog
    private let kept = Mutex(Kept())

    /// Creates a ledger kept in `file`; `nil` keeps it in memory only.
    package init(file: URL?, log: any HostLog) {
        self.file = file
        self.log = log
    }

    /// Creates the ledger of the host's data folder `folder`, `nil` for memory only.
    package convenience init(folder: URL?, log: any HostLog) {
        self.init(file: folder?.appending(path: Self.fileName), log: log)
    }

    /// Remembers the teardown of `record`, which Delete just readied; a record without one is forgotten.
    package func keep(_ record: TrashedWorktree) {
        change { digests in
            // Entries whose record went by any path, such as a trash cleared by hand, go with the next one.
            digests = digests.filter { FileManager.default.fileExists(atPath: $0.key) }
            digests[Self.key(record)] = record.teardown.flatMap { Self.digest(record, teardown: $0) }
        }
    }

    /// True when `record` carries a teardown and it is exactly the one Delete readied for it.
    package func holds(_ record: TrashedWorktree) -> Bool {
        guard let teardown = record.teardown, let digest = Self.digest(record, teardown: teardown) else {
            return false
        }
        return kept.withLock { kept in
            load(&kept)
            return kept.digests[Self.key(record)] == digest
        }
    }

    /// Forgets the teardown of `record`, which ran, was erased without it or came back with Undo.
    package func forget(_ record: TrashedWorktree) {
        change { $0[Self.key(record)] = nil }
    }

    private func change(_ body: (inout [String: String]) -> Void) {
        kept.withLock { kept in
            load(&kept)
            let before = kept.digests
            body(&kept.digests)
            guard kept.digests != before else { return }
            save(kept.digests)
        }
    }

    private func load(_ kept: inout Kept) {
        guard !kept.isLoaded else { return }
        kept.isLoaded = true
        guard let file else { return }
        do {
            guard let data = try StoredFile.read(file) else { return }
            kept.digests = try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            // Without the ledger no readied teardown runs: they stay in the trash, which loses nothing.
            log.error("Trash teardowns not read", detail: String(describing: error))
        }
    }

    private func save(_ digests: [String: String]) {
        guard let file else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try StoredFile.write(try encoder.encode(digests), to: file)
        } catch {
            log.error("Trash teardowns not saved", detail: FileFailure.text(of: error))
        }
    }

    private static func key(_ record: TrashedWorktree) -> String {
        record.recordFile.standardizedFileURL.path(percentEncoded: false)
    }

    private static func digest(_ record: TrashedWorktree, teardown: TrashedWorktree.Teardown) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fingerprinted = Fingerprinted(
            recordFile: key(record),
            trashedFolder: record.trashedFolder.standardizedFileURL.path(percentEncoded: false),
            projectRoot: record.projectRoot,
            teardown: teardown
        )
        guard let data = try? encoder.encode(fingerprinted) else { return nil }
        return SHA256Digest.hex(of: data)
    }
}
