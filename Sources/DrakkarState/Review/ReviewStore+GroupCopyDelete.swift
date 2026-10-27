import DrakkarCore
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
                snapshot = try await RemovalContext(project: store, base: base).snapshot(of: part.copy.path, mergedTip: nil)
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
        if let change = Self.change(of: fresh, since: facts, choice: choice) {
            notice = .failure(title: "\(name) not deleted: it changed", detail: change)
            return
        }
        let plans: [[RemovalStep]]
        switch Self.plans(of: fresh, choice: choice) {
        case .success(let steps):
            plans = steps
        case .failure(let refusal):
            notice = .failure(title: "\(name) not deleted", detail: refusal.reason)
            return
        }
        if Self.runsSetup(in: fresh, app: app) {
            notice = .failure(title: "\(name) not deleted", detail: "A setup is running in it. Try again once it ends.")
            return
        }
        await removeGroupCopy(fresh, plans: plans, choice: choice, folder: folder, app: app)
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
        var stopped = false
        var touched: [ProjectStore] = [project]
        for (removal, steps) in zip(facts.removals, plans) {
            guard let store = groupStore(at: removal.projectRoot) else {
                stopped = true
                break
            }
            if !touched.contains(where: { $0 === store }) { touched.append(store) }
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
            if !report(result, name: "\(name) in \(removal.repository)", target: removal.base, undo: nil) {
                stopped = true
                break
            }
        }
        let told = notice
        if !stopped, facts.root == nil {
            do {
                _ = try await project.services.worktrees.removeGroupCopyFolderIfOnlyLinks(folder)
            } catch {
                Self.log.error("Removing a copy's folder failed: \(String(describing: error), privacy: .private)")
            }
        }
        for store in touched.reversed() { await store.refreshGit() }
        if stopped {
            notice = told
        } else {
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
        app.restoreRetiredTabs(batch: batch, in: worktrees)
    }
}
