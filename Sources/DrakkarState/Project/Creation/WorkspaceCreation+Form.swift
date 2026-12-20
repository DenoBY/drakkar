import DrakkarCore
import DrakkarModel
import Foundation

extension ProjectStore {
    /// The folder a new workspace named `name` gets, for the preview in the New workspace form.
    ///
    /// - Returns: `nil` until a refresh has read where the project's workspaces live.
    package func newWorkspaceFolder(named name: String) -> URL? {
        watch.worktreeLayout?.workspacesFolder(project: project.root).appending(path: name, directoryHint: .isDirectory)
    }

    /// A free name made from `name` for the branch type, such as `login-redirect-2`, for "Use …".
    ///
    /// - Parameters:
    ///   - type: The branch type chosen in the form, `nil` for none.
    ///   - name: The name the user typed.
    /// - Returns: The first name whose branch no local branch, agent copy or creation still running
    ///   holds; `nil` when the name has nothing a branch can keep or the branch list cannot be read.
    package func freeBranchName(type: String?, name: String) async -> String? {
        await freeBranchName(type: type, name: name, in: [project.root])
    }

    /// A free name made from `name` for the branch type, free in each repository of `roots`: the projects of
    /// a workspace of a folder of several repositories.
    ///
    /// - Returns: `nil` when the name has nothing a branch can keep or a branch list cannot be read.
    package func freeBranchName(type: String?, name: String, in roots: [URL]) async -> String? {
        let slug = BranchName.slug(from: name)
        guard !slug.isEmpty else { return nil }
        // Branches of creations still running are not in git yet.
        var taken = creations.reservedBranches
        for root in roots {
            let store = projectStore(at: root)
            taken.formUnion(store?.copies.compactMap(\.branch) ?? [])
            do {
                taken.formUnion(try await services.git.refs(in: root).filter { $0.kind == .local }.map(\.name))
            } catch {
                Self.log.error("Branch list failed", error: error)
                return nil
            }
        }
        var candidate = WorkspaceCreation.nextName(after: slug)
        for _ in 0..<Self.freeNameAttempts {
            if BranchNameProblem.check(BranchName.compose(type: type, name: candidate), existing: taken) == nil {
                return candidate
            }
            candidate = WorkspaceCreation.nextName(after: candidate)
        }
        return nil
    }

    /// How many numbered names "Use …" tries before it gives up.
    private static let freeNameAttempts = 100

    /// What is wrong with the branch a New workspace form would make, `nil` when it can be used.
    ///
    /// A blank name is fine: the branch is then `ws-N`. Taken means a local branch of that name exists.
    ///
    /// - Parameters:
    ///   - type: The branch type chosen in the form, `nil` for none.
    ///   - name: What the user typed.
    /// - Returns: The problem.
    package func branchNameProblem(type: String?, name: String?) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let branch = BranchName.compose(type: type, name: name)
        return BranchNameProblem.check(branch, existing: await takenBranches(in: project.root))
    }

    /// Local branches of the project at `root` and the branches its known copies have checked out.
    func takenBranches(in root: URL) async -> Set<String> {
        let store = projectStore(at: root)
        var taken = Set(store?.copies.compactMap(\.branch) ?? [])
        do {
            taken.formUnion(try await services.git.refs(in: root).filter { $0.kind == .local }.map(\.name))
        } catch {
            // The manager refuses an existing branch itself; the form just cannot say so early.
            Self.log.error("Branch list failed", error: error)
        }
        return taken
    }
}
