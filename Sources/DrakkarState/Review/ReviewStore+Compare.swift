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
        return comparison == .sinceBase && compareBase == baseBranch(of: target)
    }

    /// The branch a copy is measured against by default: the base kept in its linked workspace, else
    /// the main checkout's branch.
    package func baseBranch(of workspace: WorkspaceModel) -> String {
        project?.defaultBase(of: workspace) ?? mainBranch
    }

    /// Finds the base of a copy's branch from its pull request (once `gh` told it), the default branch
    /// (`origin/HEAD`, else `main` or `master`) and the main checkout, in the order of ``ReviewBaseLookup/base(remote:)``.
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
            parent: await parentOfAgentCopy(workspace),
            pullRequest: pullRequestBases[Self.key(workspace)],
            defaultBranch: defaultBranch,
            mainBranch: workspace.isMain ? project.main.branch : project.mergeTarget(of: workspace).branch,
            linkedBase: workspace.isMain ? nil : project.linkedBase(of: workspace),
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        )
        return lookup.base(remote: Self.remote)
    }

    /// The copy an agent's copy or a child workspace was made from, with the branch or the HEAD commit
    /// to compare with.
    private func parentOfAgentCopy(_ copy: WorkspaceModel) async -> ReviewBaseLookup.Parent? {
        guard let project, let parent = project.parentWorkspace(of: copy) else { return nil }
        var ref = parent.branch
        if ref == nil {
            ref = try? await project.services.git.status(in: parent.path).head
        }
        guard let ref else { return nil }
        return ReviewBaseLookup.Parent(name: name(of: parent), ref: ref)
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
    /// busy branches (``freeRefs(_:busy:)``), the target's own branch and the found base.
    package func baseChoices() async -> [BaseBranch] {
        if let sole = soleProject { return await baseChoices(inProject: sole.project.prefix) }
        guard let project, let target else { return [] }
        let refs = await project.branchRefs()
        // Re-check after await: the review may have moved to another copy.
        guard self.target === target else { return [] }
        return Self.baseChoices(refs, branch: target.branch, found: foundBase?.name, busy: project.busyBranches)
    }

    static func baseChoices(
        _ refs: [BranchRef],
        branch: String?,
        found: String?,
        busy: BusyBranches = BusyBranches()
    ) -> [BaseBranch] {
        bases(freeRefs(refs, busy: busy), main: "", excluding: "").filter { $0.name != found && $0.name != branch }
    }

    /// The refs a base list may offer: all but the branches checked out in a workspace or an agent's
    /// copy, the upstreams only workspaces have, and agents' branches.
    ///
    /// Busy branches are told by fact, not by a name prefix: a user's own `worktree-ssh-keys`, or an
    /// `origin/worktree-…` no workspace tracks, stays in the list.
    static func freeRefs(_ refs: [BranchRef], busy: BusyBranches) -> [BranchRef] {
        let locals = refs.filter { $0.kind == .local }
        let free = locals.filter { !busy.workspaces.contains($0.name) }
        // A workspace branch made with `git switch -c fix origin/main` tracks origin/main too; an upstream
        // a free branch tracks or is named after is shared and stays.
        let tracked = Set(free.compactMap(\.upstream))
        let named = Set(free.map(\.name))
        let owned = Set(locals.filter { busy.workspaces.contains($0.name) }.compactMap(\.upstream)).filter {
            !tracked.contains($0) && !named.contains(ReviewNaming.remoteBranch(fromUpstream: $0))
        }
        return refs.filter { ref in
            if isAgentBranch(ref, owned: busy.agentCopies) { return false }
            switch ref.kind {
            case .local: return !busy.workspaces.contains(ref.name)
            case .remote: return !owned.contains(ref.name)
            case .head, .tag: return true
            }
        }
    }

    /// True for a branch an agent made: one with an agent's branch prefix, or one checked out in an
    /// agent's copy, which is how the generic `worktree-` prefix is told from a user's branch.
    static func isAgentBranch(_ ref: BranchRef, owned: Set<String>) -> Bool {
        let name = ref.kind == .remote ? ReviewNaming.remoteBranch(fromUpstream: ref.name) : ref.name
        if owned.contains(name) { return true }
        return AgentWorktreeConventions.all.flatMap(\.branchPrefixes).contains { prefix in
            // Claude's `worktree-` is generic; only its `worktree-agent-` is proof without a copy.
            prefix == "worktree-" ? name.hasPrefix("worktree-agent-") : name.hasPrefix(prefix)
        }
    }
}
