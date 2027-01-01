import DrakkarModel
import DrakkarServices
import Foundation

extension ReviewStore {
    /// True when the counts of the target's row in the Workspaces list measure what Review shows: your
    /// branch's uncommitted changes, a workspace's work since it left the main branch.
    package var showsWorkspaceListCounts: Bool {
        guard let target else { return false }
        if target.isMain { return comparison == .uncommitted }
        return comparison == .sinceBase && compareBase == baseBranch(of: target)
    }

    /// What the "vs" side of the switch says: the branch of the copy and the base it is compared with; `nil`
    /// without a base, and while a commit is shown.
    ///
    /// The projects of a copy of several shown together say their base when they share it, else `base` with each
    /// one's in the hint; their rows pick their bases, so ▾ opens no list.
    package var compareLabel: ReviewCompareLabel? {
        guard let target, comparison.commit == nil else { return nil }
        if targetProjects.isEmpty || changes?.shownSlice != nil {
            guard let base = compareBase else { return nil }
            let found = foundBase?.name == base ? foundBase?.label : nil
            let (shownBase, note) = ReviewCompareLabel.split(found, branch: base)
            let branch =
                changes?.branch.flatMap { _ in changes?.folderBranch }
                ?? changes?.shownSlice.map { $0.facts.branch ?? name(of: target) } ?? branchName(of: target)
            let isSwapped = comparison.branch != nil
            return ReviewCompareLabel(
                branch: branch,
                base: shownBase,
                note: isSwapped ? nil : note,
                opensBaseList: true,
                isSwapped: isSwapped
            )
        }
        let compared = projects.compactMap { slice in slice.compareBase.map { (slice.project.name, $0) } }
        guard let first = compared.first else { return nil }
        let branches = Set(projects.map(\.facts.branch))
        let branch = branches.count == 1 ? branches.first.flatMap(\.self) ?? name(of: target) : name(of: target)
        guard compared.contains(where: { $0.1 != first.1 }) else {
            return ReviewCompareLabel(branch: branch, base: first.1, opensBaseList: false)
        }
        let hint = compared.map { "\($0.0) vs \($0.1)" }.joined(separator: " · ")
        return ReviewCompareLabel(branch: branch, base: "base", opensBaseList: false, hint: hint)
    }

    /// The branch of a copy of one repository as the switch names it: your branch by the name Review shows, a
    /// detached copy by its name.
    private func branchName(of workspace: WorkspaceModel) -> String {
        workspace.isMain ? name(of: workspace) : workspace.branch ?? name(of: workspace)
    }

    /// Shows the changes of your branch compared with `base`, as picking it in the base list does.
    ///
    /// Diff with of a branch's menu. In a folder of several, `repository` is the branch's project, which the panel
    /// then shows alone.
    ///
    /// - Parameters:
    ///   - base: The branch, as git takes it: `staging`, `origin/staging`.
    ///   - repository: The branch's repository: this project, or a project of its folder of several.
    package func review(against base: String, in repository: ProjectStore) {
        guard let project, project.repository.hasRepositories else { return }
        let main = project.main
        let key = Self.key(main)
        let shown = target === main
        let root = PathKey.normalized(repository.project.root)
        let places = project.projects(of: main)
        // A folder of several reads each project's base by the project's branch, also while it holds one project.
        if let place = places.first(where: { PathKey.normalized($0.root) == root }) {
            if places.count > 1 { memory.pickedProjects[key] = place.prefix }
            let found = shown ? slice(of: place.prefix)?.foundBase?.name : nil
            memory.pickedBases[Self.branchKey(of: place, branch: repository.main.branch)] = base == found ? nil : base
        } else {
            let found = shown ? foundBase?.name : memory.foundBases[key]?.name
            memory.pickedBases[Self.branchKey(main)] = base == found ? nil : base
        }
        project.reviewTabs.bringForward(main)
        compare(main, .sinceBase)
        project.windowMode.showChangesPanel()
    }

    package func swapSides() {
        guard let changes, changes.commit == nil else { return }
        if changes.branch != nil { return leaveBranch(of: changes, for: .sinceBase) }
        if let branch = changes.otherSide { show(branch, besides: changes) }
    }

    package var aheadOfCopy: ReviewAheadOfCopy? {
        guard let changes, changes.comparison == .sinceBase, changes.baseAhead > 0, !changes.isLoading,
            changes.loadError == nil, changes.files.isEmpty, changes.agentFiles.isEmpty, !isTargetMerged,
            let label = compareLabel, label.opensBaseList
        else { return nil }
        return ReviewAheadOfCopy(
            title: "\(label.branch) has nothing new.",
            detail: "\(label.base) is \(plural(changes.baseAhead, "commit")) ahead."
        )
    }

    /// The branch a copy is measured against by default: its parent's branch for a child workspace, else
    /// the main checkout's branch.
    package func baseBranch(of workspace: WorkspaceModel) -> String {
        project?.defaultBases.defaultBase(of: workspace) ?? mainBranch
    }

    /// Finds the base of a copy's branch from the default branch (`origin/HEAD`, else `main` or `master`) and
    /// the main checkout, in the order of ``ReviewBaseLookup/base(remote:)``.
    func findBase(of workspace: WorkspaceModel, branch: String?) async -> ReviewBase? {
        guard let project else { return nil }
        let refs = await project.reviewGit.branchRefs()
        let defaultBranch = await readDefaultBranch(in: project.project.root, branch: branch)
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: workspace.isMain,
            parent: await parentOfAgentCopy(workspace),
            defaultBranch: defaultBranch.name,
            defaultBranchIsGuessed: defaultBranch.isGuessed,
            mainBranch: workspace.isMain ? project.main.branch : project.mergeTarget(of: workspace).branch,
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        )
        return lookup.base(remote: Self.remote)
    }

    func readDefaultBranch(in root: URL, branch: String?) async -> (name: String?, isGuessed: Bool) {
        guard let git = project?.services.git else { return (nil, false) }
        do {
            return try await git.reviewDefaultBranch(remote: Self.remote, for: branch, in: root)
        } catch {
            Self.log.error("Reading origin/HEAD failed", error: error)
            return (nil, false)
        }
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

    /// Reads the base list of the copy, or of its project with the prefix `prefix` from that project's row.
    ///
    /// - Returns: `nil` when the review moved on meanwhile: to another copy, or out of "vs" for the copy's list; a
    ///   project's row picks its base from either side.
    package func baseList(inProject prefix: String? = nil) async -> ReviewBaseList? {
        let target = self.target
        let branches: [BaseBranch]
        if let prefix {
            branches = await baseChoices(inProject: prefix)
        } else {
            branches = await baseChoices()
        }
        let slice = prefix.flatMap(slice(of:))
        // Re-check after await: the review may have moved to another copy or out of "vs"; a project's row picks
        // its base from either side.
        guard self.target === target, prefix != nil || comparison.comparesBranches,
            let current = prefix == nil ? compareBase : slice?.compareBase
        else { return nil }
        return ReviewBaseList(current: current, found: prefix == nil ? foundBase : slice?.foundBase, branches: branches)
    }

    /// The branches the base list offers below the found base: local ones, then origin's, without
    /// busy branches (``freeRefs(_:busy:)``), the target's own branch and the found base.
    package func baseChoices() async -> [BaseBranch] {
        if let shown = changes?.shownSlice { return await baseChoices(inProject: shown.project.prefix) }
        guard let project, let target else { return [] }
        let refs = await project.reviewGit.branchRefs()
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
        bases(freeRefs(refs, busy: busy)).filter { $0.name != found && $0.name != branch }
    }

    /// The branches of `refs` a base list offers: local ones, then origin's without its `HEAD`.
    static func bases(_ refs: [BranchRef]) -> [BaseBranch] {
        let local = refs.filter { $0.kind == .local }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        return local.map { BaseBranch(name: $0.name, isRemote: false) }
            + remotes.map { BaseBranch(name: $0.name, isRemote: true) }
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
            if isAgentBranch(ref, owned: busy.agentCopies, prefixes: busy.agentPrefixes) { return false }
            switch ref.kind {
            case .local: return !busy.workspaces.contains(ref.name)
            case .remote: return !owned.contains(ref.name)
            case .head, .tag: return true
            }
        }
    }

    /// True for a branch an agent made: one with a prefix that proves an agent's branch
    /// (``AgentWorktreeConvention/provingBranchPrefixes``), or one checked out in an agent's copy, which is
    /// how a generic prefix such as `worktree-` is told from a user's branch.
    static func isAgentBranch(_ ref: BranchRef, owned: Set<String>, prefixes: [String]) -> Bool {
        let name = ref.kind == .remote ? ReviewNaming.remoteBranch(fromUpstream: ref.name) : ref.name
        return owned.contains(name) || prefixes.contains { name.hasPrefix($0) }
    }
}
