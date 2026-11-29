import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    /// Counts the files of `copy` changed since its stop was first read, beyond the files git stopped on.
    ///
    /// Abort loses them too: it resets the index and the work tree. `nil` when git could not tell: the question
    /// then says they may be lost, rather than that there are none.
    package func changesSinceStop(_ operation: GitOperation, in copy: WorkspaceModel) async -> Int? {
        do {
            return try await services.git.changesSinceStop(operation, in: copy.path).count
        } catch {
            Self.log.error("Changes since a stop unreadable", error: error)
            return nil
        }
    }

    /// Undoes the merge or rebase stopped in `copy`, after the user confirmed what is lost.
    ///
    /// - Parameters:
    ///   - operation: The one the user saw; another kind stopped meanwhile is left alone.
    ///   - copy: The main checkout or a workspace.
    /// - Returns: Why git refused, `nil` when it went through.
    package func abortOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String? {
        let failure: String?
        do {
            try await services.git.abort(operation, in: copy.path)
            failure = nil
        } catch {
            failure = Self.message(of: error)
        }
        await refreshGit()
        return failure
    }

    /// Finishes the merge stopped in `copy` with its own message, or replays the rest of its rebase.
    ///
    /// Git refuses while a file still holds conflict markers, and nothing changes then.
    /// - Parameters:
    ///   - operation: The one the user saw; another kind stopped meanwhile is left alone.
    ///   - copy: The main checkout or a workspace.
    /// - Returns: Why git refused, `nil` when it went through: finished, or the rebase stopped on a later commit.
    package func continueOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String? {
        let failure: String?
        do {
            _ = try await services.git.continueOperation(operation, in: copy.path)
            failure = nil
        } catch {
            failure = Self.message(of: error)
        }
        await refreshGit()
        return failure
    }

    /// Leaves out the commit the rebase stopped in `copy` is replaying and replays the rest, after the user
    /// confirmed what is lost.
    ///
    /// - Parameters:
    ///   - operation: The stop the user saw; another stop meanwhile is left alone.
    ///   - copy: The main checkout or a workspace.
    /// - Returns: Why git refused, `nil` when it went through: finished, or stopped on a later commit.
    package func skipOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String? {
        let failure: String?
        do {
            _ = try await services.git.skip(operation, in: copy.path)
            failure = nil
        } catch {
            failure = Self.message(of: error)
        }
        await refreshGit()
        return failure
    }
}
