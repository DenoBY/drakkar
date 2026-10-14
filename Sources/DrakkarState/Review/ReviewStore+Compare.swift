import DrakkarCore
import DrakkarServices
import Foundation

/// The base of the `Uncommitted | vs <base>` switch: found, never stored on disk.
extension ReviewStore {
    /// True when the counts of the target's row in the Workspaces list measure what Review shows: your
    /// branch's uncommitted changes, a workspace's work since it left the main branch.
    package var showsWorkspaceListCounts: Bool {
        guard let target else { return false }
        if target.isMain { return comparison == .uncommitted }
        return comparison == .sinceBase && compareBase == mainBranch
    }

    /// Finds the base of a copy's branch from its pull request (once `gh` told it), `origin/HEAD` and the
    /// main checkout, in the order of ``ReviewBaseLookup/base(remote:)``.
    func findBase(of workspace: WorkspaceModel, branch: String?) async -> ReviewBase? {
        guard let project else { return nil }
        let refs = await project.branchRefs()
        let defaultBranch: String?
        do {
            defaultBranch = try await project.services.git.defaultBranch(remote: Self.remote, in: project.project.root)
        } catch {
            Self.log.error("Reading origin/HEAD failed: \(String(describing: error), privacy: .private)")
            defaultBranch = nil
        }
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: workspace.isMain,
            pullRequest: pullRequestBases[Self.key(workspace)],
            defaultBranch: defaultBranch,
            mainBranch: project.main.branch,
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        )
        return lookup.base(remote: Self.remote)
    }

    /// Takes the target of a copy's open pull request as its base; the changes are read again when that
    /// moves the base of the copy under review.
    func usePullRequestBase(_ request: PullRequest?, of workspace: WorkspaceModel) {
        let key = Self.key(workspace)
        let base = request.flatMap {
            $0.state == .open ? ReviewBase(name: $0.base, source: .pullRequest(number: $0.number)) : nil
        }
        guard pullRequestBases[key] != base else { return }
        pullRequestBases[key] = base
        guard target === workspace, pickedBases[Self.branchKey(workspace)] == nil else { return }
        reload()
    }

    /// The branches the base list offers below the found base: local ones, then origin's, without
    /// workspace branches, the target's own branch and the found base.
    package func baseChoices() async -> [BaseBranch] {
        guard let project, let target else { return [] }
        let refs = await project.branchRefs()
        let prefix = project.app?.settings.branchPrefix ?? WorktreeLayout().branchPrefix
        // Re-check after await: the review may have moved to another copy.
        guard self.target === target else { return [] }
        return Self.baseChoices(refs, prefix: prefix, branch: target.branch, found: foundBase?.name)
    }

    static func baseChoices(_ refs: [BranchRef], prefix: String, branch: String?, found: String?) -> [BaseBranch] {
        bases(refs, prefix: prefix, main: "", excluding: "").filter { $0.name != found && $0.name != branch }
    }
}
