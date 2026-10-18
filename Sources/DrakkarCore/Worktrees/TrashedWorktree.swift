import Foundation

/// A worktree folder Delete moved to the trash instead of erasing it, so Undo can bring it back.
///
/// It is saved as `<entry>.json` next to the moved folder `<entry>/`. The folder's git entry stays
/// (git lists it as prunable) with the mark ``markFileName`` in it, so the inventory leaves it out; its
/// branch is deleted only when the trash is purged.
package struct TrashedWorktree: Sendable, Hashable, Codable {
    /// How the purge deletes the branch, as the user confirmed it in the Delete dialog.
    package enum BranchDeletion: String, Sendable, Hashable, Codable {
        /// `git branch -d`.
        case merged
        /// `git branch -D`.
        case force
    }

    package var version: Int
    /// The folder name in the trash: `<short id>-<worktree name>`.
    package var entry: String
    /// Where the worktree was, as git spells it.
    package var originalPath: String
    /// The trash folder that holds the entry.
    package var trashFolder: String
    /// The main checkout of the repository the worktree belongs to.
    package var projectRoot: String
    /// The repository's common git directory.
    package var commonDir: String
    /// The id of the worktree's entry under `<common dir>/worktrees`.
    package var gitdirID: String
    /// The worktree's branch, `nil` for a detached HEAD.
    package var branch: String?
    /// The branch tip when the folder went; the purge keeps a branch that moved since.
    package var branchTip: String?
    /// What the purge does to the branch; `nil` keeps it.
    package var deleteBranch: BranchDeletion?
    /// The branch that must still hold ``branchTip`` for the purge to delete the branch.
    ///
    /// Set when the branch goes with `-D` because its tip was verified merged: a squash, a merge into a
    /// parent, a merged child Drakkar removed by itself. `nil` when the user chose the deletion, and in
    /// records written before the field.
    package var mergedInto: String?
    /// The folder whose HEAD `git branch -d` checks the branch against, such as the workspace an agent's
    /// copy was made from; `nil` checks in ``projectRoot``, as do records written before the field.
    package var branchCheckFolder: String?
    package var deletedAt: Date
    /// Shared by everything one Delete trashed: Undo brings them back together.
    package var batch: UUID
    /// The order the worktrees went in; Undo brings them back in reverse, parents before the copies in them.
    package var sequence: Int

    /// The format this version of Drakkar writes.
    package static let currentVersion = 1
    /// The file in the worktree's gitdir that marks it as trashed; it holds the path of the record.
    package static let markFileName = "drakkar-trashed"
    /// The trash folder under the workspace root.
    package static let rootTrashFolder = ".trash"
    /// The trash folder in the common git directory, for worktrees outside the workspace root.
    package static let commonDirTrashFolder = "drakkar-trash"

    package init(
        entry: String,
        originalPath: String,
        trashFolder: String,
        projectRoot: String,
        commonDir: String,
        gitdirID: String,
        branch: String?,
        branchTip: String?,
        deleteBranch: BranchDeletion?,
        mergedInto: String? = nil,
        branchCheckFolder: String? = nil,
        deletedAt: Date,
        batch: UUID,
        sequence: Int
    ) {
        self.mergedInto = mergedInto
        self.branchCheckFolder = branchCheckFolder
        version = Self.currentVersion
        self.entry = entry
        self.originalPath = originalPath
        self.trashFolder = trashFolder
        self.projectRoot = projectRoot
        self.commonDir = commonDir
        self.gitdirID = gitdirID
        self.branch = branch
        self.branchTip = branchTip
        self.deleteBranch = deleteBranch
        self.deletedAt = deletedAt
        self.batch = batch
        self.sequence = sequence
    }

    /// The moved folder.
    package var trashedFolder: URL {
        URL(filePath: trashFolder, directoryHint: .isDirectory).appending(path: entry, directoryHint: .isDirectory)
    }

    /// The record next to the moved folder.
    package var recordFile: URL {
        URL(filePath: trashFolder, directoryHint: .isDirectory).appending(path: entry + ".json")
    }

    /// The worktree's entry under `<common dir>/worktrees`.
    package var gitdir: URL {
        URL(filePath: commonDir, directoryHint: .isDirectory)
            .appending(path: "worktrees", directoryHint: .isDirectory)
            .appending(path: gitdirID, directoryHint: .isDirectory)
    }

    package var original: URL {
        URL(filePath: originalPath, directoryHint: .isDirectory)
    }

    /// The worktree's folder name, for notices.
    package var name: String {
        original.lastPathComponent
    }

    /// Returns the trash folder for a worktree: on the same volume as the folder, so the move is a rename.
    ///
    /// - Parameters:
    ///   - worktree: The worktree folder, symlinks resolved.
    ///   - root: The workspace root with symlinks resolved, `nil` while workspaces live in the repository.
    ///   - commonDir: The repository's common git directory.
    /// - Returns: `<root>/.trash` for a worktree under the root, else `<common dir>/drakkar-trash`.
    package static func trashFolder(for worktree: URL, root: URL?, commonDir: URL) -> URL {
        if let root, WorktreeClassifier.directoryPath(worktree).hasPrefix(WorktreeClassifier.directoryPath(root)) {
            return root.appending(path: rootTrashFolder, directoryHint: .isDirectory)
        }
        return commonDir.appending(path: commonDirTrashFolder, directoryHint: .isDirectory)
    }

    /// True when the purge may run: Undo is over or the entry outlived `maxAge`.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - maxAge: How long an entry may stay in the trash at most.
    /// - Returns: True once the entry is `maxAge` old.
    package func isExpired(now: Date, maxAge: TimeInterval) -> Bool {
        now.timeIntervalSince(deletedAt) >= maxAge
    }

    /// Decodes a record; `nil` when the data is not one.
    package static func decode(_ data: Data) -> TrashedWorktree? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TrashedWorktree.self, from: data)
    }

    /// Encodes the record with sorted keys.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
