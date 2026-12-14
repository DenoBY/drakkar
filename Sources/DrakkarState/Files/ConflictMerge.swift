import DrakkarModel
import DrakkarServices
import Foundation

/// A file of a merge or rebase stopped in a copy, open in Merge… from Files or Commit: what the editor starts
/// from, and the stop its result resolves.
package struct ConflictMerge: Sendable, Hashable {
    /// The common version, the branch's on the left and the incoming one on the right.
    package var input: MergeFileInput
    /// The stop the versions were read at: Apply resolves the file only while git still waits there.
    package var operation: GitOperation
    /// The folder of the copy the stop is in.
    package var copy: URL

    /// The left side's name and role: `main` `current`.
    package var left: OperationText.MergeSide { OperationText.mergeLeft(operation) }
    /// The right side's name and role: `origin/main` `incoming`.
    package var right: OperationText.MergeSide { OperationText.mergeRight(operation) }
    /// What the result is: `main after the merge`.
    package var result: String { OperationText.mergeResult(operation) }

    /// Returns true when Merge… opens `path` of `operation`: a text file git still waits on, with markers or
    /// merged without them as `.gitattributes` asks.
    ///
    /// A binary file, a side's deletion and the other conflicts no edit of the file resolves are resolved by
    /// a choice instead.
    package static func opens(_ path: String, of operation: GitOperation) -> Bool {
        operation.conflictedPaths.contains(path)
            && (!operation.terminalPaths.contains(path) || operation.conflictKinds[path] == .unmarkedText)
    }
}

/// Why Merge… did not open on a file in conflict, in plain words.
package struct ConflictMergeFailure: Error, Sendable, Hashable {
    package var detail: String
}

extension ProjectStore {
    /// Reads `path` of the merge or rebase stopped in `copy` for Merge…: git's common version and both sides',
    /// the branch's on the left whichever of them git calls ours.
    ///
    /// - Parameters:
    ///   - path: The file's path in the copy, a text conflict of `operation` (``ConflictMerge/opens(_:of:)``).
    ///   - operation: The stop as the caller last read it.
    ///   - copy: The folder of the main checkout or a workspace.
    /// - Returns: What Merge… opens.
    /// - Throws: Why it does not: git keeps no text of a side, or reading failed.
    package func conflictMerge(_ path: String, of operation: GitOperation, in copy: URL)
        async throws(ConflictMergeFailure) -> ConflictMerge
    {
        let refusal = ConflictMergeFailure(detail: "\(path) is not text Merge… can open.")
        guard ConflictMerge.opens(path, of: operation) else { throw refusal }
        let sides: MergeSides
        do {
            // `./` makes the path relative to the copy, which may sit below the repository's root.
            sides = try await MergeSides.read("./\(path)", at: operation, in: copy, git: services.git)
        } catch {
            throw ConflictMergeFailure(detail: ErrorText.of(error))
        }
        guard let input = MergeFileInput(path: path, isSynced: false, sides: sides) else { throw refusal }
        return ConflictMerge(input: input, operation: operation, copy: copy)
    }

    /// Resolves the file of `merge` with Merge…'s result `text`: writes it with the file's line endings and
    /// byte order mark, keeping its mode, and stages it; then reads the copies' status again.
    ///
    /// A file changed on disk since Merge… opened, as by an agent, is not written over.
    /// - Returns: Why it was not resolved, as when git moved on from the stop or the file changed; `nil` once
    ///   it is.
    @discardableResult
    package func applyConflictMerge(_ merge: ConflictMerge, text: String) async -> String? {
        let failure: String?
        do {
            try await services.git.resolve(
                merge.input.path,
                with: merge.input.contents(of: text),
                replacing: merge.input.onDisk,
                of: merge.operation,
                in: merge.copy
            )
            failure = nil
        } catch {
            failure = ErrorText.of(error)
        }
        await refreshGit()
        return failure
    }
}

extension ConflictMergeFailure: UserFacingError {
    package var sentence: String { detail }
}
