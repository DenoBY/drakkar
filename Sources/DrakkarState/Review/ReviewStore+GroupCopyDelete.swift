import DrakkarModel
import DrakkarServices
import Foundation

/// Delete of a subagent's copy of a workspace of a folder of several repositories: the copy of every project,
/// each by the rules of its own repository, into one trash batch, then the copy's folder; one Undo brings all
/// of it back. A copy goes only as a whole, as Clean up takes it.
extension ReviewStore {
    /// Reads what Delete of the subagent's copy shown as the row `row` removes: the copy of every project, its
    /// work measured against the branch of the worktree it was made from.
    ///
    /// - Returns: The facts, `nil` when the row stands for no such copy.
    /// - Throws: git's error when a project's worktrees cannot be read.
    package func groupCopyDeleteFacts(of row: WorkspaceModel) async throws -> GroupDeleteFacts? {
        guard let project, let copy = project.groupCopy(of: row) else { return nil }
        let folder = PathKey.normalized(copy.folder)
        var members: [ProjectRemoval] = []
        var root: ProjectRemoval?
        for part in copy.parts {
            let store = part.store
            guard let madeFrom = store.agentWorktrees.first(where: { $0.value.contains { $0 === part.copy } })?.key
            else { continue }
            let base = store.countBase(of: madeFrom)
            let snapshot: RemovalSnapshot
            do {
                let context = RemovalContext(project: store, base: base)
                snapshot = try await context.snapshot(of: part.copy.path, mergedTip: nil)
            } catch RemovalReadError.notListed {
                continue
            }
            guard let removed = snapshot.targetMember else { continue }
            var removal = ProjectRemoval(
                projectRoot: store.project.root,
                base: base,
                removed: removed,
                children: snapshot.members.filter { !snapshot.isTarget($0) },
                teardown: nil,
                agent: nil,
                agentBusy: false,
                snapshot: snapshot
            )
            removal.madeFrom = madeFrom
            // A root that is a repository has its own copy at the folder, which holds the others.
            if PathKey.normalized(part.copy.path) == folder {
                root = removal
            } else {
                members.append(removal)
            }
        }
        guard !members.isEmpty || root != nil else { return nil }
        return GroupDeleteFacts(
            workspace: row,
            group: copy.group,
            members: members,
            root: root,
            keptFiles: [],
            // The branches Drakkar's hook made are no branches of the user's: merged, they go with the copy.
            defaultChoice: RemovalChoice(deleteBranch: .ifMerged),
            copyFolder: copy.folder
        )
    }

    /// Opens Delete of the subagent's copy shown as `row` once every project's copy is read; `nil`, with a
    /// notice when git failed, when there is nothing to delete.
    package func freshGroupCopyDeleteFacts(of row: WorkspaceModel) async -> GroupDeleteFacts? {
        do {
            guard let facts = try await groupCopyDeleteFacts(of: row) else {
                notice = .failure(title: "\(row.name) not deleted", detail: "No project's copy is listed in it.")
                return nil
            }
            return facts
        } catch {
            notice = .failure(title: "\(row.name) not deleted", detail: Self.removalMessage(error))
            return nil
        }
    }

    /// Deletes the subagent's copy of `facts` as the user confirmed it: every project's copy is read again
    /// first, and nothing goes when one changed beyond what `facts` showed; then each goes, deepest first,
    /// into one trash batch, and the folder once only links to the root are left in it.
    func runGroupCopyDelete(_ facts: GroupDeleteFacts, choice: RemovalChoice) async {
        guard let project, let app = project.app, let folder = facts.copyFolder, !isRunning else { return }
        let name = facts.workspace.name
        let key = PathKey.normalized(folder)
        // Clean up and the removal on a subagent's stop take the copy as a whole too: one of them at a time.
        guard app.removingGroupCopies.insert(key).inserted else {
            notice = Self.busyNotice(facts.workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            app.removingGroupCopies.remove(key)
        }
        guard let fresh = await freshGroupCopyDeleteFacts(of: facts.workspace) else { return }
        switch Self.copyPlans(of: fresh, since: facts, choice: choice, app: app) {
        case .success(let plans):
            await removeGroupCopy(fresh, plans: plans, choice: choice, folder: folder, app: app)
        case .failure(let refusal):
            notice = .failure(title: "\(name) not deleted", detail: refusal.reason)
        }
    }

    /// The plan of every project's copy of `fresh`, read again right before Delete; why nothing goes when one
    /// changed since `facts`, needs a confirmation `choice` lacks or runs a setup.
    private static func copyPlans(
        of fresh: GroupDeleteFacts,
        since facts: GroupDeleteFacts,
        choice: RemovalChoice,
        app: AppStore
    ) -> Result<[[RemovalStep]], GroupDeleteRefusal> {
        if let change = change(of: fresh, since: facts, choice: choice) {
            return .failure(GroupDeleteRefusal(reason: "It changed. \(change)"))
        }
        if runsSetup(in: fresh, app: app) {
            return .failure(GroupDeleteRefusal(reason: "A setup is running in it. Try again once it ends."))
        }
        return plans(of: fresh, choice: choice)
    }

    /// Runs the plans of every project's copy of `facts`, the root's own last, then removes the folder.
    private func removeGroupCopy(
        _ facts: GroupDeleteFacts,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        folder: URL,
        app: AppStore
    ) async {
        guard let project else { return }
        let name = facts.workspace.name
        let batch = UUID()
        let worktrees = facts.removals.flatMap(\.snapshot.members).map(\.path) + [folder]
        // The subagent runs in the folder and writes into every project: none may run while one goes.
        let keys = Set(worktrees.map(PathKey.normalized))
        for store in app.projects { store.retireTabs(at: keys, mergedInto: nil, batch: batch) }
        let (gone, touched) = await removeParts(of: facts, plans: plans, choice: choice, batch: batch, app: app)
        let told = notice
        if gone, facts.root == nil {
            do {
                _ = try await project.services.worktrees.removeGroupCopyFolderIfOnlyLinks(folder)
            } catch {
                Self.log.error("Removing a copy's folder failed: \(String(describing: error), privacy: .private)")
            }
        }
        for store in touched where store !== project { await store.refreshGit() }
        await project.refreshGit()
        if gone {
            // A branch that stays is told with the Undo of the whole copy.
            var title = "\(name) deleted"
            var detail = ""
            if case .deleted(let said, let more, _, _, _)? = told { (title, detail) = (said, more) }
            notice = .deleted(
                title: title,
                detail: detail,
                teardownFailed: false,
                output: nil,
                undo: app.trash.holds(batch) ? DeleteUndo(batch: batch, name: name) : nil
            )
        }
        // A folder that stayed keeps its agents, stopped.
        await app.restoreRetiredTabs(batch: batch, in: worktrees)
    }

    /// Removes every project's copy of `facts` by its plan, each through the store of its repository, into
    /// `batch`; stops at the first that does not go, its notice saying why.
    ///
    /// - Returns: Whether every one went, and the stores that removed any.
    private func removeParts(
        of facts: GroupDeleteFacts,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        batch: UUID,
        app: AppStore
    ) async -> (gone: Bool, stores: [ProjectStore]) {
        var stores: [ProjectStore] = []
        for (removal, steps) in zip(facts.removals, plans) {
            guard let store = groupStore(at: removal.projectRoot) else { return (false, stores) }
            if !stores.contains(where: { $0 === store }) { stores.append(store) }
            await stopLeftBehind(in: removal.snapshot)
            let verifiedIn = removal.snapshot.forcesVerifiedTip(choice) ? removal.base : nil
            let result = await store.removeWorktrees(
                plan: steps,
                preferences: app.preferences(for: removal.projectRoot),
                trash: TrashRequest(
                    root: store.worktreeLayout?.root,
                    batch: batch,
                    mergedInto: verifiedIn,
                    // `-d` asks the branch of the worktree the copy was made from, as Clean up does.
                    branchCheckFolder: removal.madeFrom
                )
            )
            app.trash.keep(result.trashed, batch: batch)
            store.noteWorkspaceRemoved()
            notice = nil
            let name = "\(facts.workspace.name) in \(removal.repository)"
            if !report(result, name: name, target: removal.base, undo: nil) { return (false, stores) }
        }
        return (true, stores)
    }
}
