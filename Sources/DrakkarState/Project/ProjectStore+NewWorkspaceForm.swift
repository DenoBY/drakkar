import DrakkarCore
import Foundation

extension ProjectStore {
    /// The folder a new workspace named `name` gets, for the preview in the New workspace form.
    ///
    /// - Returns: `nil` until a refresh has read where the project's workspaces live.
    package func newWorkspaceFolder(named name: String) -> URL? {
        worktreeLayout?.workspacesFolder(project: project.root).appending(path: name, directoryHint: .isDirectory)
    }

    /// A free name made from `name` for the branch type, such as `login-redirect-2`, for "Use …".
    ///
    /// - Parameters:
    ///   - type: The branch type chosen in the form, `nil` for none.
    ///   - name: The name the user typed.
    ///   - alsoIn: Roots of the other projects of a linked workspace: the name is free in all of them.
    /// - Returns: The first name whose branch no local branch, agent copy or creation still running
    ///   holds; `nil` when the name has nothing a branch can keep or the branch list cannot be read.
    package func freeBranchName(type: String?, name: String, alsoIn: [URL] = []) async -> String? {
        let slug = BranchName.slug(from: name)
        guard !slug.isEmpty else { return nil }
        // Branches of creations still running are not in git yet.
        var taken = reservedBranches
        for root in [project.root] + alsoIn {
            let store = projectStore(at: root)
            taken.formUnion(store?.copies.compactMap(\.branch) ?? [])
            do {
                taken.formUnion(try await services.git.refs(in: root).filter { $0.kind == .local }.map(\.name))
            } catch {
                Self.log.error("Branch list failed: \(String(describing: error), privacy: .private)")
                return nil
            }
        }
        var candidate = Self.nextName(after: slug)
        for _ in 0..<Self.freeNameAttempts {
            if BranchNameProblem.check(BranchName.compose(type: type, name: candidate), existing: taken) == nil {
                return candidate
            }
            candidate = Self.nextName(after: candidate)
        }
        return nil
    }

    /// How many numbered names "Use …" tries before it gives up.
    private static let freeNameAttempts = 100
}
