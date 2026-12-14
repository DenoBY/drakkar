#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What rolling back blocks of changes of one file asks for.
package struct BlockRollbackRequest: Codable, Sendable, Hashable {
    /// The working copy.
    package var repository: URL
    /// The file, relative to the working copy.
    package var path: String
    /// The file's path at `revision`: its old path when it was renamed.
    package var basePath: String
    /// What the blocks go back to: the commit HEAD was at when the diff was read, or the commit a
    /// workspace left main at.
    package var revision: String
    /// Blocks of the diff from `revision` to the file on disk.
    package var blocks: [ChangeBlock]
    /// The lines of the file the diff was made from; the disk must still hold them.
    package var expectedLines: [String]
    /// The old lines the diff showed, by zero-based index (``FileDiff/oldSideLines``); `revision` must
    /// still hold them.
    package var expectedBaseLines: [Int: String]

    package init(
        repository: URL,
        path: String,
        basePath: String,
        revision: String,
        blocks: [ChangeBlock],
        expectedLines: [String],
        expectedBaseLines: [Int: String]
    ) {
        self.repository = repository
        self.path = path
        self.basePath = basePath
        self.revision = revision
        self.blocks = blocks
        self.expectedLines = expectedLines
        self.expectedBaseLines = expectedBaseLines
    }
}

/// How rolling back blocks of changes ended.
package enum BlockRollbackOutcome: Codable, Sendable, Hashable {
    /// What a rollback did to the index.
    package enum Index: Codable, Sendable, Hashable {
        /// Nothing of the blocks was staged.
        case untouched
        /// The staged blocks went back too, so they do not come back with the next commit.
        case rolledBack
        /// A staged version of the lines differs from the one on disk that went back; it stays staged.
        case keptStaged
    }

    /// The file was written; `index` says what became of the staged version.
    case rolledBack(index: Index)
    /// Nothing was written: the file on disk, or the version it goes back to, is no longer the one the
    /// diff was made from.
    case changedOnDisk
}

/// Why rolling back blocks of changes failed.
package enum BlockRollbackError: Error, Codable, Sendable, Hashable {
    /// The revision has no such file, so there is nothing to go back to.
    case missingBase(path: String, revision: String)
    /// The file on disk was rolled back, but writing the index failed; `reason` is git's.
    case indexNotUpdated(path: String, reason: String)
}

extension BlockRollbackError: UserFacingError {
    package var sentence: String {
        switch self {
        case .missingBase(let path, _): "\(path) is not in the version it goes back to"
        case .indexNotUpdated(_, let reason): "Rolled back on disk only: \(reason)"
        }
    }
}
