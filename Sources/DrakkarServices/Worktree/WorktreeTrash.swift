import DrakkarModel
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

    /// Writes the record again, such as with a failed teardown, while it is still in the trash.
    ///
    /// - Throws: `WorktreeTrashError.folderGone` when the record is gone, as after a purge or Undo;
    ///   `fileOperationFailed` when it cannot be written.
    package static func save(_ record: TrashedWorktree) throws(WorktreeTrashError) {
        guard exists(record.recordFile.path(percentEncoded: false)) else {
            throw .folderGone(path: record.recordFile.path(percentEncoded: false))
        }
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
        // `lstat`: a link in the entry's place goes itself, never what it points to.
        var info = stat()
        guard lstat(lstatPath(folder), &info) == 0 else { return }
        do {
            try FileManager.default.removeItem(atPath: lstatPath(folder))
        } catch {
            throw .fileOperationFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// True when the entry and the moved folder in it are folders themselves, not links to elsewhere.
    package static func holdsFolder(_ record: TrashedWorktree) -> Bool {
        [record.trashEntry, record.trashedFolder].allSatisfy { url in
            var info = stat()
            return lstat(lstatPath(url), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
    }

    /// The path of `url` without a trailing `/`, with which `lstat` would follow a link.
    private static func lstatPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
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

    /// Returns the records in a trash folder, each one that describes an entry of this folder.
    package static func records(in folder: URL) -> [TrashedWorktree] {
        let path = folder.path(percentEncoded: false)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            // The folder appears with the first Delete.
            return []
        }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            read(folder.appending(path: name))
        }
    }

    /// Reads the record of `record` again from its file, `nil` once it is gone.
    package static func reread(_ record: TrashedWorktree) -> TrashedWorktree? {
        read(record.recordFile)
    }

    /// Reads the record in `file`; `nil` when there is none, or when it names any other place than its own
    /// entry beside `file`: whoever can write the trash must not point a purge at other folders.
    private static func read(_ file: URL) -> TrashedWorktree? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)),
            let record = TrashedWorktree.decode(data),
            (1...TrashedWorktree.currentVersion).contains(record.version),
            isOneName(record.entry), isOneName(record.name),
            samePath(record.recordFile, file)
        else { return nil }
        return record
    }

    private static func isOneName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    /// True when git's entry of the worktree carries the mark naming this record.
    package static func isMarked(_ record: TrashedWorktree) -> Bool {
        guard let data = FileManager.default.contents(atPath: markFile(record).path(percentEncoded: false)) else {
            return false
        }
        let path = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        return samePath(URL(filePath: path), record.recordFile)
    }

    /// True when two files are one, `/var` and `/private/var` alike.
    private static func samePath(_ first: URL, _ second: URL) -> Bool {
        let key = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false) }
        return key(first) == key(second)
    }

    /// Takes the entry's lock, so two purges, of this Drakkar or another sharing the trash, never work on
    /// one entry at once.
    ///
    /// - Returns: The lock, `nil` when another purge holds it or it cannot be taken.
    package static func lock(_ record: TrashedWorktree) -> EntryLock? {
        let file = record.recordFile.deletingPathExtension().appendingPathExtension("lock")
        let descriptor = open(file.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return EntryLock(file: file, descriptor: descriptor)
    }

    /// A trash entry's lock; ``release(_:)`` lets it go.
    package struct EntryLock: Sendable {
        fileprivate let file: URL
        fileprivate let descriptor: Int32
    }

    /// Lets the lock go, removing its file once the entry's record is gone.
    package static func release(_ lock: EntryLock) {
        // Removed while held: a purge that opened the file meanwhile finds the record gone and stops.
        if !exists(lock.file.deletingPathExtension().appendingPathExtension("json").path(percentEncoded: false)) {
            unlink(lock.file.path(percentEncoded: false))
        }
        // `LOCK_UN` before `close`: a process starting meanwhile may hold the descriptor until its exec.
        flock(lock.descriptor, LOCK_UN)
        close(lock.descriptor)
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
