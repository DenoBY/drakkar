import DrakkarModel
import DrakkarServices
import Foundation

/// A conflict no edit of a file resolves, open in Resolve conflict: what each side holds and the stop it was
/// read at.
package struct ConflictPick: Sendable, Hashable {
    package var details: ConflictDetails
    /// The stop the conflict was read at: a choice resolves it only while git still waits there.
    package var operation: GitOperation
    /// The folder of the copy the stop is in.
    package var copy: URL

    /// The choices that resolve it, in the order the window offers them.
    package var choices: [ConflictChoice] { details.kind.choices }

    /// The path the window names it by.
    package var path: String { OperationText.conflictPath(details) }

    /// The left side's name and role, as Merge… names them: `main` `current`.
    package var left: OperationText.MergeSide { OperationText.mergeLeft(operation) }
    /// The right side's name and role: `feature/pty` `incoming`.
    package var right: OperationText.MergeSide { OperationText.mergeRight(operation) }

    /// The names of the sides, as the buttons and questions say them.
    package var names: OperationText.SideNames { OperationText.SideNames(operation) }

    /// Returns the question `choice` asks before it goes ahead; `nil` when it loses no work, as when every
    /// file it removes holds a version a side keeps.
    package func question(choosing choice: ConflictChoice) -> ConflictQuestion? {
        let losses = details.losses(choosing: choice)
        guard !losses.isEmpty else { return nil }
        return OperationText.question(choosing: choice, losing: losses, in: details, of: operation, names: names)
    }
}

/// Why Resolve conflict did not open, in plain words.
package struct ConflictPickFailure: Error, Sendable, Hashable {
    package var detail: String
}

extension ProjectStore {
    /// Reads the conflict at `path` of the merge or rebase stopped in `copy` for Resolve conflict.
    ///
    /// - Parameters:
    ///   - path: One of ``GitOperation/terminalPaths``; either path of a file against a link opens the pair.
    ///   - operation: The stop as the caller last read it.
    ///   - copy: The folder of the main checkout or a workspace.
    /// - Returns: The conflict; `nil` when it is resolved already or an edit of the file resolves it.
    /// - Throws: Why it does not open, as when git moved on from the stop.
    package func conflictPick(_ path: String, of operation: GitOperation, in copy: URL)
        async throws(ConflictPickFailure) -> ConflictPick?
    {
        do {
            return try await services.git.conflictDetails(path, of: operation, in: copy).map { details in
                ConflictPick(details: details, operation: operation, copy: copy)
            }
        } catch {
            throw ConflictPickFailure(detail: ErrorText.of(error))
        }
    }

    /// Resolves the conflict of `pick` with `choice`, after its question when it loses work, then reads the
    /// copies' status again; a submodule whose folder stayed where it was is told in a notice.
    ///
    /// Nothing is touched when the conflict or its files changed since `pick` was read, as by an agent.
    /// - Returns: Why it was not resolved; `nil` once it is.
    @discardableResult
    package func resolveConflict(_ pick: ConflictPick, choosing choice: ConflictChoice) async -> String? {
        let failure: String?
        do {
            let outcome = try await services.git.resolve(
                pick.details,
                choosing: choice,
                of: pick.operation,
                in: pick.copy
            )
            if case .submoduleLeft(let path, let reason) = outcome {
                let left = OperationText.submoduleLeft(path, reason: reason, choice: choice, names: pick.names)
                notice = .done(title: left.title, detail: left.detail)
            }
            failure = nil
        } catch GitError.changedOnDisk(let path) {
            failure = OperationText.choiceChangedOnDisk(path)
        } catch {
            failure = ErrorText.of(error)
        }
        await refreshGit()
        return failure
    }
}

extension ConflictPickFailure: UserFacingError {
    package var sentence: String { detail }
}
