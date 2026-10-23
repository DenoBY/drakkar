import DrakkarCore
import Foundation
import os

/// Why a worktree folder did not go to the trash or come back from it.
package enum WorktreeTrashError: Error, Sendable, Hashable {
    /// The folder could not be renamed, such as across volumes (`EXDEV`).
    case moveFailed(reason: String)
    /// Something is at the worktree's old path now; Undo does not replace it.
    case pathTaken(path: String)
    /// The trashed folder is gone, so there is nothing to bring back.
    case folderGone(path: String)
    /// Git no longer has the worktree's entry, such as after `git worktree prune`.
    case entryGone(path: String)
    case fileOperationFailed(path: String, reason: String)

    /// One sentence for a notice.
    package var message: String {
        switch self {
        case .moveFailed(let reason): "The folder could not be moved: \(reason)"
        case .pathTaken(let path): "Something is at \(path) now; the folder stays in the trash."
        case .folderGone: "The folder is no longer in the trash."
        case .entryGone(let path): "git no longer knows the worktree at \(path); the folder stays in the trash."
        case .fileOperationFailed(let path, let reason): "\(path): \(reason)"
        }
    }
}

/// Moves worktree folders into the trash and back, and keeps their records and marks.
///
/// A move is a rename on one volume: instant and undoable. It never copies; when the rename fails the
/// caller removes the worktree as before.
package struct WorktreeTrash: Sendable {
    /// Renames a folder; throws when it cannot, such as across volumes.
    package typealias Mover = @Sendable (_ from: URL, _ to: URL) throws -> Void

    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let move: Mover

    /// Creates the trash.
    /// - Parameter move: Renames a folder; tests pass one that fails.
    package init(move: @escaping Mover = WorktreeTrash.rename) {
        self.move = move
    }

    /// `rename(2)`, which fails with `EXDEV` instead of copying across volumes as `FileManager` would.
    package static func rename(_ from: URL, _ to: URL) throws {
        if Darwin.rename(from.path(percentEncoded: false), to.path(percentEncoded: false)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Moves the worktree folder into the trash: the record first, then the mark, then the rename.
    ///
    /// - Parameter record: Where the folder was and where it goes.
    /// - Throws: `WorktreeTrashError`; nothing stays behind then, the folder is where it was.
    package func put(_ record: TrashedWorktree) throws(WorktreeTrashError) {
        do {
            // The trash folder and the entry that holds the moved folder under its own name.
            try FileManager.default.createDirectory(
                at: record.trashedFolder.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try record.encoded().write(to: record.recordFile, options: .atomic)
            try Data(record.recordFile.path(percentEncoded: false).utf8)
                .write(to: Self.markFile(record), options: .atomic)
        } catch {
            Self.forget(record)
            Self.dropEmptyEntry(record)
            throw .fileOperationFailed(path: record.trashFolder, reason: error.localizedDescription)
        }
        do {
            try move(record.original, record.trashedFolder)
        } catch {
            Self.forget(record)
            Self.dropEmptyEntry(record)
            throw .moveFailed(reason: error.localizedDescription)
        }
    }

    /// Writes the record again, such as with a failed teardown.
    ///
    /// - Throws: `WorktreeTrashError.fileOperationFailed` when it cannot be written.
    package static func save(_ record: TrashedWorktree) throws(WorktreeTrashError) {
        do {
            try record.encoded().write(to: record.recordFile, options: .atomic)
        } catch {
            throw .fileOperationFailed(
                path: record.recordFile.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    /// Moves a trashed folder back to its old path and drops its record and mark.
    ///
    /// - Throws: `WorktreeTrashError` when the old path is taken, the folder or git's entry is gone, or
    ///   the rename fails; the trash is left as it was then.
    package func takeBack(_ record: TrashedWorktree) throws(WorktreeTrashError) {
        let fileManager = FileManager.default
        let original = record.original.path(percentEncoded: false)
        guard !Self.exists(original) else {
            throw .pathTaken(path: original)
        }
        guard Self.exists(record.trashedFolder.path(percentEncoded: false)) else {
            throw .folderGone(path: record.trashedFolder.path(percentEncoded: false))
        }
        guard Self.exists(record.gitdir.path(percentEncoded: false)) else {
            throw .entryGone(path: original)
        }
        do {
            try fileManager.createDirectory(
                at: record.original.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try move(record.trashedFolder, record.original)
        } catch {
            throw .moveFailed(reason: error.localizedDescription)
        }
        Self.forget(record)
        Self.dropEmptyEntry(record)
    }

    /// Deletes the trashed folder for good, with the entry that holds it, off the caller's actor: it may
    /// hold many files.
    ///
    /// - Throws: `WorktreeTrashError.fileOperationFailed` when the folder stays.
    @concurrent
    package static func erase(_ record: TrashedWorktree) async throws(WorktreeTrashError) {
        let folder = record.trashEntry
        guard exists(folder.path(percentEncoded: false)) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            throw .fileOperationFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Drops the record and the mark, leaving the folder and git's entry as they are.
    package static func forget(_ record: TrashedWorktree) {
        for file in [record.recordFile, markFile(record)] where exists(file.path(percentEncoded: false)) {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                // A stale mark whose record is gone no longer hides the worktree; a stale record is
                // purged again later.
                log.error("Dropping a trash file failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Removes the folder that held a moved folder once it is empty; records of version 1 have none.
    private static func dropEmptyEntry(_ record: TrashedWorktree) {
        guard record.trashEntry != record.trashedFolder else { return }
        // `rmdir` leaves a folder that still holds something, such as the moved folder after a failed move back.
        _ = Darwin.rmdir(record.trashEntry.path(percentEncoded: false))
    }

    /// Returns the records in a trash folder.
    package static func records(in folder: URL) -> [TrashedWorktree] {
        let path = folder.path(percentEncoded: false)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            // The folder appears with the first Delete.
            return []
        }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            FileManager.default.contents(atPath: folder.appending(path: name).path(percentEncoded: false))
                .flatMap(TrashedWorktree.decode)
        }
    }

    /// True when the gitdir belongs to a worktree in the trash: marked, with its record still there.
    ///
    /// A mark whose record is gone hides nothing: the worktree then shows as missing and can be forgotten.
    package static func isTrashed(gitdir: URL) -> Bool {
        let mark = gitdir.appending(path: TrashedWorktree.markFileName)
        guard let data = FileManager.default.contents(atPath: mark.path(percentEncoded: false)) else {
            return false
        }
        let record = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        return !record.isEmpty && exists(record)
    }

    private static func markFile(_ record: TrashedWorktree) -> URL {
        record.gitdir.appending(path: TrashedWorktree.markFileName)
    }

    private static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}
