import DrakkarCore
import Foundation

/// What rolling back blocks of changes of one file asks for.
package struct BlockRollbackRequest: Sendable, Hashable {
    /// The working copy.
    package var repository: URL
    /// The file, relative to the working copy.
    package var path: String
    /// The file's path at `revision`: its old path when it was renamed.
    package var basePath: String
    /// What the blocks go back to: `HEAD`, or the commit a workspace left main at.
    package var revision: String
    /// Blocks of the diff from `revision` to the file on disk.
    package var blocks: [ChangeBlock]
    /// The lines of the file the diff was made from; the disk must still hold them.
    package var expectedLines: [String]

    package init(
        repository: URL,
        path: String,
        basePath: String,
        revision: String,
        blocks: [ChangeBlock],
        expectedLines: [String]
    ) {
        self.repository = repository
        self.path = path
        self.basePath = basePath
        self.revision = revision
        self.blocks = blocks
        self.expectedLines = expectedLines
    }
}

/// How rolling back blocks of changes ended.
package enum BlockRollbackOutcome: Sendable, Hashable {
    /// The file was written; `staged` when the change was in the index and the index was updated too.
    case rolledBack(staged: Bool)
    /// Nothing was written: the file on disk is no longer the one the diff was made from.
    case changedOnDisk
}

/// Why rolling back blocks of changes failed.
package enum BlockRollbackError: Error, Sendable, Hashable {
    /// The revision has no such file, so there is nothing to go back to.
    case missingBase(path: String, revision: String)
}

/// Rolls blocks of changes of one file back to a revision, the rest of the file as it is: Review's ↶,
/// as familiar's `_revert_hunk` (`review.py`).
package struct BlockRollbacker: Sendable {
    private let git: any GitClient
    private let files: any ProjectFiles

    package init(git: any GitClient, files: any ProjectFiles) {
        self.git = git
        self.files = files
    }

    /// Writes the file with the blocks rolled back, if it is still the file the diff was made from.
    ///
    /// A change that was staged would come back with the next commit, so when the index holds the
    /// file as it is on disk, the index takes the result too.
    /// - Parameter request: The file, its blocks and what they go back to.
    /// - Returns: Whether it was written and staged, or that the file changed on disk.
    /// - Throws: ``BlockRollbackError``, `GitError`, ``ProjectFilesError`` when reading or writing fails.
    package func rollBack(_ request: BlockRollbackRequest) async throws -> BlockRollbackOutcome {
        let file = request.repository.appending(path: request.path)
        // The diff is a snapshot and the file is live: claude or the editor may have written it since.
        guard case .bytes(let current) = try await files.snapshot(file),
            let text = String(data: current, encoding: .utf8),
            BlockRollback.lines(of: text) == request.expectedLines
        else { return .changedOnDisk }
        guard
            let old = try await git.fileContents(request.basePath, at: .ref(request.revision), in: request.repository)
        else { throw BlockRollbackError.missingBase(path: request.basePath, revision: request.revision) }
        let staged = try await isStaged(current, path: request.path, in: request.repository)
        let reverted = BlockRollback.revert(request.blocks, old: old, new: current)
        guard try await files.write(reverted, to: file, ifUnchangedFrom: .bytes(current)) == .written else {
            return .changedOnDisk
        }
        if staged { try await git.add(paths: [request.path], in: request.repository) }
        return .rolledBack(staged: staged)
    }

    /// True when the index holds `contents` and they differ from HEAD: the change was added to git.
    ///
    /// A file committed as it is also matches the index, but nothing of it waits in the index.
    private func isStaged(_ contents: Data, path: String, in repository: URL) async throws -> Bool {
        guard try await git.fileContents(path, at: .index, in: repository) == contents else { return false }
        return try await git.fileContents(path, at: .ref("HEAD"), in: repository) != contents
    }
}
