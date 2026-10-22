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
package enum BlockRollbackOutcome: Sendable, Hashable {
    /// What a rollback did to the index.
    package enum Index: Sendable, Hashable {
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
package enum BlockRollbackError: Error, Sendable, Hashable {
    /// The revision has no such file, so there is nothing to go back to.
    case missingBase(path: String, revision: String)
    /// The file on disk was rolled back, but writing the index failed; `reason` is git's.
    case indexNotUpdated(path: String, reason: String)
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

    /// Writes the file with the blocks rolled back, if it is still the file the diff was made from and
    /// the revision still holds the old lines the diff showed.
    ///
    /// A change that was staged would come back with the next commit, so the blocks go back in the
    /// index too, but only where the index holds the very lines on disk that went back: a staged
    /// version the user made of the same lines is not what the diff showed, and it stays. Versions are
    /// read as a checkout writes them, so the line endings of a file with `core.autocrlf` or `eol=crlf`
    /// stay as they are.
    /// - Parameter request: The file, its blocks and what they go back to.
    /// - Returns: Whether it was written and what became of the index, or that the file or the revision changed.
    /// - Throws: ``BlockRollbackError``, `GitError`, ``ProjectFilesError`` when reading or writing fails;
    ///   ``BlockRollbackError/indexNotUpdated(path:reason:)`` when only the index could not be written.
    package func rollBack(_ request: BlockRollbackRequest) async throws -> BlockRollbackOutcome {
        let file = request.repository.appending(path: request.path)
        // The diff is a snapshot and the file is live: claude or the editor may have written it since.
        guard case .bytes(let current) = try await files.snapshot(file, readingAtMost: .max),
            let text = String(data: current, encoding: .utf8),
            BlockRollback.lines(of: text) == request.expectedLines
        else { return .changedOnDisk }
        let repository = request.repository
        guard let old = try await git.checkoutContents(request.basePath, at: .ref(request.revision), in: repository)
        else { throw BlockRollbackError.missingBase(path: request.basePath, revision: request.revision) }
        let oldLines = String(data: old, encoding: .utf8).map(BlockRollback.lines(of:)) ?? []
        guard
            BlockRollback.fits(
                request.blocks,
                old: oldLines,
                newCount: request.expectedLines.count,
                expected: request.expectedBaseLines
            )
        else { return .changedOnDisk }
        let reverted = BlockRollback.revert(request.blocks, old: old, new: current)
        let staged = try await stagedVersion(request, old: old, current: current, reverted: reverted)
        guard try await files.write(reverted, to: file, ifUnchangedFrom: .bytes(current)) == .written else {
            return .changedOnDisk
        }
        if let contents = staged.contents {
            do {
                try await git.stage(contents, at: request.path, in: repository)
            } catch {
                throw BlockRollbackError.indexNotUpdated(path: request.path, reason: Self.reason(error))
            }
        }
        return .rolledBack(index: staged.index)
    }

    /// The index's version of the file with the blocks rolled back there too, `nil` when it stays as it
    /// is, and what that does to the index.
    ///
    /// A file committed as it is matches the index too, but nothing of it waits there.
    private func stagedVersion(
        _ request: BlockRollbackRequest,
        old: Data,
        current: Data,
        reverted: Data
    ) async throws -> (contents: Data?, index: BlockRollbackOutcome.Index) {
        let repository = request.repository
        guard let index = try await git.checkoutContents(request.path, at: .index, in: repository),
            try await git.checkoutContents(request.path, at: .ref("HEAD"), in: repository) != index
        else { return (nil, .untouched) }
        if index == current { return (reverted, .rolledBack) }
        let staged = try await git.diff(
            .staged(base: request.revision),
            paths: [request.path],
            contextLines: 0,
            in: repository
        )
        // Without git seeing the rename the index's blocks are not against the old file.
        guard let diff = staged.first(where: { $0.change.path == request.path }),
            (diff.change.oldPath ?? diff.change.path) == request.basePath
        else { return (nil, .untouched) }
        // What the index holds that the disk does not: lines changed again after they were staged.
        let unstaged =
            try await git.diff(.unstaged, paths: [request.path], contextLines: 0, in: repository)
            .first { $0.change.path == request.path }?.changeBlocks ?? []
        let met = diff.changeBlocks.filter { block in request.blocks.contains { Self.meet(block.old, $0.old) } }
        // A staged block inside a rolled-back one, whose lines the disk still holds as staged, is what the
        // diff showed: it goes back in the index too. One the disk changed again is another version.
        let same = met.filter { staged in
            request.blocks.contains { Self.contains($0.old, staged.old) }
                && !unstaged.contains { Self.meet($0.old, staged.new) }
        }
        let contents = same.isEmpty ? nil : BlockRollback.revert(same, old: old, new: index)
        if same.count < met.count { return (contents, .keptStaged) }
        return (contents, same.isEmpty ? .untouched : .rolledBack)
    }

    /// True when `inner` lies inside `outer`; an empty one at its edge counts too.
    private static func contains(_ outer: Range<Int>, _ inner: Range<Int>) -> Bool {
        outer.lowerBound <= inner.lowerBound && inner.upperBound <= outer.upperBound
    }

    private static func reason(_ error: any Error) -> String {
        if case GitError.commandFailed(_, _, let message, _) = error { return message }
        return String(describing: error)
    }

    /// True when two ranges of old lines share a line, or an empty one (an insertion) touches the other.
    private static func meet(_ one: Range<Int>, _ other: Range<Int>) -> Bool {
        guard !one.isEmpty, !other.isEmpty else {
            return one.lowerBound <= other.upperBound && other.lowerBound <= one.upperBound
        }
        return one.overlaps(other)
    }
}
