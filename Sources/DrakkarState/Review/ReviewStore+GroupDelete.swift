import DrakkarModel
import DrakkarServices
import Foundation

/// A workspace of a folder of several repositories as Delete would remove it: each project's worktree by
/// the rules of its own repository, then the folder.
package struct GroupDeleteFacts {
    /// The workspace's row in the folder's project.
    package var workspace: WorkspaceModel
    package var group: WorkspaceGroup
    /// Every project's worktree but the root's own, as its repository's removal sees it.
    package var members: [ProjectRemoval]
    /// The root's own worktree, the folder itself, when the root is a repository.
    package var root: ProjectRemoval?
    /// Files in the folder of a root without git that no project holds and that are no link to the root:
    /// they keep the folder, the projects' worktrees go.
    package var keptFiles: [String]
    /// What Delete does unless the user picks otherwise: the branches as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// The folder of the subagent's copy of the workspace this Delete removes, the row `workspace` standing
    /// for it; `nil` for the workspace itself.
    package var copyFolder: URL?

    /// Every removal in the order it runs: the projects first, the root's own worktree last.
    var removals: [ProjectRemoval] { members + (root.map { [$0] } ?? []) }

    /// Returns what the removal needs before it can run with `choice`: every project's confirmations in one
    /// summary, blocked when any project is.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        var merged: RemovalSummary?
        for outcome in removals.map({ $0.outcome(for: choice) }) {
            switch outcome {
            case .ready:
                continue
            case .blocked:
                return outcome
            case .needsConfirmation(let summary):
                guard var combined = merged else {
                    merged = summary
                    continue
                }
                combined.entries += summary.entries
                combined.losesWork = combined.losesWork || summary.losesWork
                combined.isBusy = combined.isBusy || summary.isBusy
                merged = combined
            }
        }
        return merged.map(DeleteOutcome.needsConfirmation) ?? .ready
    }
}

/// Why Delete of a workspace of several repositories does not run.
struct GroupDeleteRefusal: Error {
    let reason: String
}

extension ReviewStore {
    // MARK: - Workspace of several repositories

    /// Reads what Delete of a workspace of several repositories shows and removes.
    ///
    /// A project git no longer lists is left out: its record goes with the workspace.
    ///
    /// - Parameter workspace: The workspace's row in the folder's project.
    /// - Returns: The facts, `nil` when the row is no such workspace.
    /// - Throws: git's error when a project's worktrees cannot be read.
    package func groupDeleteFacts(of workspace: WorkspaceModel) async throws -> GroupDeleteFacts? {
        guard let project, let app = project.app, let group = project.workspaceGroup(of: workspace) else {
            return nil
        }
        let rootKey = PathKey.normalized(group.root)
        var members: [ProjectRemoval] = []
        var root: ProjectRemoval?
        for member in group.members {
            guard let removal = try await groupRemoval(of: member, in: group, app: app) else { continue }
            if PathKey.normalized(member.project) == rootKey {
                root = removal
            } else {
                members.append(removal)
            }
        }
        let settingsChoice = app.settings.defaultBranchChoice
        return GroupDeleteFacts(
            workspace: workspace,
            group: group,
            members: members,
            root: root,
            keptFiles: project.repository.isGit ? [] : try await keptFiles(in: group),
            defaultChoice: RemovalChoice(deleteBranch: settingsChoice)
        )
    }

    /// Deletes a workspace of several repositories as the user confirmed `facts`: every project's worktree,
    /// each through its own repository's plan and teardown, then the folder; all into one trash batch, so
    /// one Undo brings the whole workspace back.
    ///
    /// Everything is read again first. When a project now holds work or is busy beyond what `facts` showed,
    /// or needs a confirmation `choice` lacks, nothing is removed. A project whose removal stops keeps the
    /// folder and stays in the workspace.
    ///
    /// - Parameters:
    ///   - facts: What the user saw.
    ///   - choice: What the user confirmed and what happens to the branches; it applies to every project.
    package func runGroupDelete(_ facts: GroupDeleteFacts, choice: RemovalChoice) async {
        guard facts.copyFolder == nil else {
            await runGroupCopyDelete(facts, choice: choice)
            return
        }
        let workspace = facts.workspace
        let key = PathKey.normalized(workspace.path)
        guard let project, let app = project.app, !isRunning else { return }
        // The Add would keep the record of a workspace gone; while Delete holds it, no Add starts.
        if project.isAddingProject(to: facts.group.id) {
            notice = .failure(
                title: "\(workspace.name) not deleted",
                detail: "A project is being added to it. Try again once that is done."
            )
            return
        }
        guard project.finishingByUser.insert(key).inserted else {
            notice = Self.busyNotice(workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        guard let fresh = await freshGroupDeleteFacts(of: workspace) else { return }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return }
        if let change = Self.change(of: fresh, since: facts, choice: choice) {
            notice = .failure(title: "\(workspace.name) not deleted: it changed", detail: change)
            return
        }
        let plans: [[RemovalStep]]
        switch Self.plans(of: fresh, choice: choice) {
        case .success(let steps):
            plans = steps
        case .failure(let refusal):
            notice = .failure(title: "\(workspace.name) not deleted", detail: refusal.reason)
            return
        }
        if Self.runsSetup(in: fresh, app: app) {
            notice = .failure(
                title: "\(workspace.name) not deleted",
                detail: "Its setup is running. Try again once it ends."
            )
            return
        }
        await removeGroup(fresh, plans: plans, choice: choice, app: app)
    }

    /// True while a setup runs, or a removal is under way, in any worktree the Delete of `facts` removes.
    static func runsSetup(in facts: GroupDeleteFacts, app: AppStore) -> Bool {
        facts.removals.contains { removal in
            removal.snapshot.members.contains { member in app.allStores.contains { $0.runsCommand(at: member.path) } }
        }
    }

    /// Reads the facts for the Delete dialog, and again right before Delete; `nil`, with a notice when git
    /// failed, when there is nothing to delete.
    package func freshGroupDeleteFacts(of workspace: WorkspaceModel) async -> GroupDeleteFacts? {
        do {
            return try await groupDeleteFacts(of: workspace)
        } catch {
            notice = .failure(title: "\(workspace.name) not deleted", detail: Self.removalMessage(error))
            return nil
        }
    }

    /// Runs the plans of `facts`, the projects first and the root's own worktree last, and tells what happened.
    private func removeGroup(
        _ facts: GroupDeleteFacts,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        app: AppStore
    ) async {
        guard let project else { return }
        let workspace = facts.workspace
        let group = facts.group
        let batch = UUID()
        let wasMerged = workspace.isMerged
        let worktrees = facts.removals.flatMap(\.snapshot.members).map(\.path) + [group.folder]
        // The agent runs in the folder and writes into every project: none may run while one goes.
        let keys = Set(worktrees.map(PathKey.normalized))
        for store in app.projects { store.retireTabs(at: keys, mergedInto: nil, batch: batch) }
        var kept: [WorkspaceGroup.Member] = []
        var firstProblem: ReviewNotice?
        for (removal, steps) in zip(facts.members, plans) {
            let result = await removeGroupMember(removal, steps: steps, choice: choice, of: group, batch: batch)
            app.trash.keep(result.trashed, batch: batch, group: group)
            notice = nil
            let gone = report(
                result,
                name: "\(workspace.name) in \(removal.repository)",
                target: removal.base,
                undo: nil
            )
            if !gone, let member = group.member(of: removal.projectRoot) { kept.append(member) }
            if case .failure = notice { firstProblem = firstProblem ?? notice }
        }
        notice = nil
        let rootPlan = facts.root == nil ? nil : plans.last
        var folderStays = !kept.isEmpty
        if !folderStays {
            folderStays = await removeGroupFolder(facts, plan: rootPlan, choice: choice, app: app, batch: batch)
        }
        if folderStays {
            keepWhatStayed(of: facts, kept: kept, app: app)
        } else {
            let undo = app.trash.holds(batch) ? batch : nil
            project.noteWorkspaceDeleted(at: PathKey.normalized(workspace.path), batch: undo, wasMerged: wasMerged)
            app.forgetGroup(group.id)
            for copy in project.copies where keys.contains(PathKey.normalized(copy.path)) {
                if target === copy { pick(project.main) }
                forget(copyAt: copy.path)
            }
        }
        // The members first: the root makes records from the markers they list.
        for store in project.members + [project] { await store.refreshGit() }
        await project.syncGroupModels()
        notice = notice ?? firstProblem ?? Self.deletedNotice(facts, folderStays: folderStays, batch: batch, app: app)
        // A folder that stayed keeps its agents, stopped.
        await app.restoreRetiredTabs(batch: batch, in: worktrees)
    }

    /// Keeps the record of a workspace whose folder stayed with the projects that did not go: it is still
    /// the workspace.
    private func keepWhatStayed(of facts: GroupDeleteFacts, kept: [WorkspaceGroup.Member], app: AppStore) {
        let rootKey = facts.root.map { PathKey.normalized($0.projectRoot) }
        var rest = facts.group
        rest.members = rest.members.filter { kept.contains($0) || PathKey.normalized($0.project) == rootKey }
        if rest.members.isEmpty { app.forgetGroup(rest.id) } else { app.keepGroup(rest) }
    }

    /// The notice after a Delete that went through, with Undo while the trash holds what it took.
    private static func deletedNotice(
        _ facts: GroupDeleteFacts,
        folderStays: Bool,
        batch: UUID,
        app: AppStore
    ) -> ReviewNotice {
        let name = facts.workspace.name
        return .deleted(
            title: folderStays ? "Deleted \(name); its folder stays" : "\(name) deleted",
            detail: facts.keptFiles.isEmpty ? "" : "Not deleted: " + facts.keptFiles.joined(separator: ", "),
            teardownFailed: false,
            output: nil,
            undo: app.trash.holds(batch) ? DeleteUndo(batch: batch, name: name) : nil
        )
    }

    /// Removes the folder once every project's worktree went: the root's own worktree through its plan, or,
    /// without git in the root, the links to the root and the folder when nothing else is left in it.
    ///
    /// - Returns: True when the folder stays.
    private func removeGroupFolder(
        _ facts: GroupDeleteFacts,
        plan: [RemovalStep]?,
        choice: RemovalChoice,
        app: AppStore,
        batch: UUID
    ) async -> Bool {
        guard let project else { return true }
        let group = facts.group
        let worktrees = project.services.worktrees
        // Drakkar's links are no work of anyone's: they go before git checks the folder, and come back with it.
        do {
            try await worktrees.unlinkRootFiles(group.root, in: group.folder)
        } catch {
            notice = .failure(
                title: "\(facts.workspace.name): its folder stays",
                detail: ProjectStore.message(of: error)
            )
            return true
        }
        guard let root = facts.root, let plan else {
            do {
                // Drakkar's own copies of the root's synced files and `.drakkar/workspace/` go too, unless they hold
                // edits.
                let agentFiles = project.services.agentFiles
                if !(await ProjectStore.uncarriedAgentFiles(at: group.folder, in: agentFiles)).keepsCopy {
                    let roots = await agentFiles.record(of: group.folder)?.roots ?? []
                    try await worktrees.removeOwnRootCopies(in: group.folder, roots: roots)
                }
                return !(try await worktrees.removeGroupFolderIfEmpty(group.folder))
            } catch {
                notice = .failure(
                    title: "\(facts.workspace.name): its folder stays",
                    detail: ProjectStore.message(of: error)
                )
                return true
            }
        }
        let result = await removeGroupMember(root, steps: plan, choice: choice, of: group, batch: batch)
        app.trash.keep(result.trashed, batch: batch, group: group)
        let gone = report(result, name: facts.workspace.name, target: root.base, undo: nil)
        if !gone { await linkRootFilesAgain(of: group) }
        return !gone
    }

    /// Puts back the links to the root's files in the folder of `group`, which stayed.
    private func linkRootFilesAgain(of group: WorkspaceGroup) async {
        guard let project else { return }
        let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
        do {
            _ = try await project.services.worktrees.linkRootFiles(
                group.root,
                into: group.folder,
                leaving: project.repository.projects.map(\.path) + [location],
                preferences: project.app?.preferences(for: group.root) ?? ProjectPreferences(root: group.root)
            )
        } catch {
            Self.log.error("Linking the root's files again failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Runs the plan of one project's worktree, in the store that reads its repository.
    ///
    /// A branch `choice` deletes with `-D` only because its tip was verified in its base goes at the purge only
    /// while that base still holds it.
    private func removeGroupMember(
        _ removal: ProjectRemoval,
        steps: [RemovalStep],
        choice: RemovalChoice,
        of group: WorkspaceGroup,
        batch: UUID
    ) async -> RemovalResult {
        guard let project, let app = project.app else { return RemovalResult(skipped: steps) }
        await stopLeftBehind(in: removal.snapshot)
        // The folder is `<location>/<root key>/<name>`: the trash goes in the location, as every workspace's.
        let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
        let verifiedIn = removal.snapshot.forcesVerifiedTip(choice) ? removal.base : nil
        let trash = TrashRequest(root: location, batch: batch, mergedInto: verifiedIn)
        let preferences = app.preferences(for: removal.projectRoot)
        guard let store = groupStore(at: removal.projectRoot) else {
            return await project.services.worktrees.remove(
                plan: steps,
                in: removal.projectRoot,
                preferences: preferences,
                trash: trash,
                projects: group.projectNames(in: project.repository.projects.map(\.path))
            )
        }
        if removal.snapshot.members.contains(where: { store.runsCommand(at: $0.path) }) {
            return RemovalResult(skipped: steps)
        }
        let result = await store.removeWorktrees(plan: steps, preferences: preferences, trash: trash)
        return result
    }

    /// The store that reads the repository at `root`: the folder's own or a member.
    func groupStore(at root: URL) -> ProjectStore? {
        guard let project else { return nil }
        let key = PathKey.normalized(root)
        return ([project] + project.members).first { PathKey.normalized($0.project.root) == key }
    }

    /// Reads one project's worktree as Delete would remove it; `nil` when git no longer lists it.
    private func groupRemoval(
        of member: WorkspaceGroup.Member,
        in group: WorkspaceGroup,
        app: AppStore
    ) async throws -> ProjectRemoval? {
        guard let project else { return nil }
        let store = groupStore(at: member.project)
        let context =
            store.map { RemovalContext(project: $0, base: member.base) }
            ?? RemovalContext.at(member.project, base: member.base, app: app, services: project.services)
        let key = PathKey.normalized(member.worktree)
        // The tip a squash took: at it the branch's commits are in the base although git's history says not.
        let mergedTip = store?.copies.first { PathKey.normalized($0.path) == key }?.mergedTip
        var snapshot: RemovalSnapshot
        do {
            snapshot = try await removalSnapshot(of: member.worktree, in: context, mergedTip: mergedTip)
        } catch RemovalReadError.notListed {
            return nil
        }
        // A root that is a repository has its window's teardown, which never runs for a workspace.
        if PathKey.normalized(member.project) == PathKey.normalized(group.root) { snapshot.teardown = nil }
        guard let removed = snapshot.targetMember else { return nil }
        // `branch -d` checks the main checkout's branch: a project wholly merged into a base the main checkout
        // is not on, or squashed at its tip, goes with `-D` at the tip that base holds, as a workspace's
        // branch does.
        let squashed = mergedTip != nil && removed.head == mergedTip
        if let store, let main = store.main.branch, member.base != main || squashed,
            removed.mergedIntoBase, removed.uniqueCommits == 0, let branch = removed.branch
        {
            let ahead = try await store.services.git.commitCount("\(main)..\(branch)", in: member.project)
            snapshot.squashedAtTip = ahead > 0
        }
        let folder = PathKey.normalized(group.folder)
        let tabs = project.tabs.filter { PathKey.normalized($0.workspacePath) == folder && $0.retirement == nil }
        return ProjectRemoval(
            projectRoot: member.project,
            base: member.base,
            removed: removed,
            children: snapshot.members.filter { !snapshot.isTarget($0) },
            teardown: snapshot.teardown,
            agent: tabs.first?.primaryKind,
            agentBusy: tabs.contains(where: \.isBusy),
            snapshot: snapshot
        )
    }

    /// The files in the folder of a root without git that are neither a project's worktree, a link to the root
    /// nor Drakkar's copy of the root's files: its synced files, `.drakkar/` and the entries its copy list
    /// copied, while unchanged.
    ///
    /// - Throws: The error of reading the folder.
    private func keptFiles(in group: WorkspaceGroup) async throws -> [String] {
        guard let project else { return [] }
        let worktrees = project.services.worktrees
        let names = try await worktrees.groupFolderEntries(group.folder, root: group.root)
        let members = Set(group.members.map { $0.worktree.standardizedFileURL.lastPathComponent })
        let synced = await project.services.agentFiles.record(of: group.folder)?.roots ?? []
        // Drakkar's copies of the root's own files go with the folder, unless edited: a synced file's edits are
        // settled in Review, an edited copy is someone's work and keeps the folder.
        let own = Set(
            [".DS_Store", DrakkarFolder.name, PlainRootCopies.notesName]
                + project.services.agents.fileSets.flatMap(\.roots)
                + synced.map { String($0.prefix { $0 != "/" }) }
                + (await worktrees.unchangedRootCopies(in: group.folder))
        )
        return names.filter { !own.contains($0) && !members.contains($0) }
    }

    /// The steps of every project, the root's own last; a confirmation `choice` lacks or a blocked project
    /// gives why not.
    static func plans(
        of facts: GroupDeleteFacts,
        choice: RemovalChoice
    ) -> Result<[[RemovalStep]], GroupDeleteRefusal> {
        var plans: [[RemovalStep]] = []
        for removal in facts.removals {
            switch removal.snapshot.plan(choice) {
            case .success(.steps(let steps)):
                plans.append(steps)
            case .success(.needsConfirmation):
                return .failure(
                    GroupDeleteRefusal(reason: "Confirm the work that would be lost and the worktrees in use first.")
                )
            case .failure(let error):
                return .failure(GroupDeleteRefusal(reason: "\(removal.repository): \(RemovalSnapshot.reason(error))"))
            }
        }
        return .success(plans)
    }

    /// Returns what got riskier in any project since `old` was shown, `nil` when nothing did.
    static func change(
        of fresh: GroupDeleteFacts,
        since old: GroupDeleteFacts,
        choice: RemovalChoice
    ) -> String? {
        for removal in fresh.removals {
            let key = PathKey.normalized(removal.removed.path)
            guard let before = old.removals.first(where: { PathKey.normalized($0.removed.path) == key }) else {
                return "\(removal.repository) is in it now."
            }
            if let change = removal.snapshot.change(since: before.snapshot, choice: choice) {
                return "\(removal.repository): \(change)"
            }
        }
        let added = Set(fresh.keptFiles).subtracting(old.keptFiles).sorted()
        return added.isEmpty ? nil : "New files in its folder: " + added.joined(separator: ", ")
    }
}
