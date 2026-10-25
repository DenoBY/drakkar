import DrakkarCore
import DrakkarServices
import Foundation

extension ReviewStore {
    // MARK: - Linked workspace

    /// Deletes or unlinks the linked workspace of the open Delete dialog.
    ///
    /// Unlink removes only the link: every member stays as an ordinary workspace and `claude` starts
    /// without `--add-dir` next time. Delete both reads every member again; when one now holds work or
    /// is busy beyond what the dialog showed, or needs a confirmation `choice` lacks, nothing is
    /// removed and the dialog shows the new state. Otherwise the link goes first, then the other
    /// members, each through its own repository's removal plan and teardown, then this workspace.
    ///
    /// - Parameters:
    ///   - action: Delete both or Unlink.
    ///   - choice: What the user confirmed and what happens to the branches; it applies to every member.
    package func runLinkedDelete(_ action: LinkedDeleteAction, choice: RemovalChoice) async {
        guard case .delete(let facts) = dialog, let link = facts.link, !isRunning, let app = project?.app else {
            return
        }
        switch action {
        case .unlink:
            closeDialog()
            await app.unlink(link.id)
        case .deleteBoth:
            await deleteBoth(facts, link: link, choice: choice, app: app)
        }
    }

    /// Reads the other members of `link` as Delete both would remove them.
    ///
    /// A member git no longer lists is left out: only the link goes with it.
    func linkedRemovals(of link: WorkspaceLink, besides workspace: WorkspaceModel) async throws -> [LinkedRemoval] {
        guard let project, let app = project.app else { return [] }
        var removals: [LinkedRemoval] = []
        for member in link.others(than: workspace.path) {
            let context = RemovalContext.at(member.projectRoot, base: member.base, app: app, services: project.services)
            let snapshot: RemovalSnapshot
            do {
                snapshot = try await removalSnapshot(of: member.worktree, in: context, mergedTip: nil)
            } catch RemovalReadError.notListed {
                continue
            }
            guard let removed = snapshot.targetMember else { continue }
            let store = app.project(at: member.projectRoot)
            let model = store?.copies.first { PathKey.normalized($0.path) == PathKey.normalized(removed.path) }
            let tabs = model.map { store?.tabs(for: $0) ?? [] } ?? []
            removals.append(
                LinkedRemoval(
                    projectRoot: member.projectRoot,
                    base: member.base,
                    removed: removed,
                    children: snapshot.members.filter { !snapshot.isTarget($0) },
                    teardown: snapshot.teardown,
                    agent: tabs.first?.primaryKind,
                    agentBusy: tabs.contains(where: \.isBusy),
                    snapshot: snapshot
                )
            )
        }
        return removals
    }

    private func deleteBoth(_ facts: DeleteFacts, link: WorkspaceLink, choice: RemovalChoice, app: AppStore) async {
        let generation = dialogGeneration
        let workspace = facts.workspace
        let key = PathKey.normalized(workspace.path)
        guard let project, project.finishingByUser.insert(key).inserted else {
            notice = Self.busyNotice(workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        let fresh: DeleteFacts
        do {
            fresh = try await deleteFacts(of: workspace, mergedTip: workspace.mergedTip)
        } catch {
            closeDialog(ifStill: generation)
            notice = .failure(title: "\(workspace.name) not deleted", detail: Self.removalMessage(error))
            return
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(workspace) else { return }
        let change = Self.change(of: fresh, since: facts, choice: choice)
        guard !refuses(fresh, since: facts, choice: choice, change: change),
            await stopsSetups(of: fresh, generation: generation, project: project, app: app)
        else { return }
        let plans: [[RemovalStep]]
        switch Self.plans(of: fresh, choice: choice) {
        case .success(let steps):
            plans = steps
        case .failure(.needsConfirmation):
            show(.delete(fresh))
            notice = .failure(
                title: "\(workspace.name) not deleted",
                detail: "Confirm the work that would be lost and the worktrees in use first."
            )
            return
        case .failure(.blocked(let reason)):
            closeDialog()
            notice = .failure(title: "\(workspace.name) not deleted", detail: reason)
            return
        }
        closeDialog()
        // One batch for every member: one Undo brings the whole linked workspace back.
        let batch = UUID()
        let members = fresh.linkedMembers.flatMap(\.snapshot.members) + fresh.snapshot.members
        retireTabs(in: members, batch: batch, app: app)
        // The link goes first: a member that a failed step keeps is an ordinary workspace from then on.
        await app.unlink(link.id)
        var memberNotice: ReviewNotice?
        for (member, steps) in zip(fresh.linkedMembers, plans.dropLast()) {
            let result = await removeMember(member, steps: steps, app: app, batch: batch)
            app.trash.keep(result.trashed, batch: batch, link: link)
            notice = nil
            _ = report(
                result,
                name: "\(workspace.name) in \(member.repository)",
                undo: result.trashed.isEmpty ? nil : DeleteUndo(batch: batch, name: workspace.name)
            )
            memberNotice = memberNotice ?? notice
        }
        notice = nil
        if let own = plans.last {
            await executeRemoval(
                own,
                of: workspace,
                snapshot: fresh.snapshot,
                choice: choice,
                batch: batch,
                link: link
            )
        }
        if notice == nil { notice = memberNotice }
        // A member that stayed keeps its agents, stopped.
        app.restoreRetiredTabs(batch: batch, in: members.map(\.path))
    }

    /// Retires every tab in `worktrees`, in whichever open project holds it: agents keep their last
    /// screens, each strip naming its own copy.
    ///
    /// Done for all members before the first step: the primary's claude writes into the other
    /// members through `--add-dir`, so it must not run while any of them is torn down.
    private func retireTabs(in worktrees: [RemovedWorktree], batch: UUID, app: AppStore) {
        let keys = Set(worktrees.map { PathKey.normalized($0.path) })
        for store in app.projects {
            store.retireTabs(at: keys, mergedInto: nil, batch: batch)
        }
    }

    /// Stops the setups the dialog showed running, then refuses as ``refusesWhileRunning(_:project:app:)``
    /// does; false when Delete both goes no further.
    private func stopsSetups(of fresh: DeleteFacts, generation: Int, project: ProjectStore, app: AppStore) async
        -> Bool
    {
        await stopSetups(in: fresh)
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(fresh.workspace) else { return false }
        return !refusesWhileRunning(fresh, project: project, app: app)
    }

    /// Refuses with a notice while a setup runs, or a removal is under way, in any worktree Delete both
    /// would remove: one the dialog did not show, so not stopped.
    ///
    /// - Returns: True when it refused.
    private func refusesWhileRunning(_ facts: DeleteFacts, project: ProjectStore, app: AppStore) -> Bool {
        let busy =
            facts.snapshot.members.contains { project.runsCommand(at: $0.path) }
            || facts.linkedMembers.contains { member in
                let store = app.project(at: member.projectRoot)
                return member.snapshot.members.contains { store?.runsCommand(at: $0.path) == true }
            }
        if busy {
            notice = .failure(
                title: "\(facts.workspace.name) not deleted",
                detail: "Its setup is running. Try again once it ends."
            )
        }
        return busy
    }

    /// Runs the plan of a member whose tabs are already closed.
    private func removeMember(
        _ member: LinkedRemoval,
        steps: [RemovalStep],
        app: AppStore,
        batch: UUID
    ) async -> RemovalResult {
        let root = member.projectRoot
        guard let services = project?.services else { return RemovalResult(skipped: steps) }
        await stopLeftBehind(in: member.snapshot)
        // The workspace root is one setting for every project.
        let trash = TrashRequest(root: project?.worktreeLayout?.root, batch: batch)
        guard let store = app.project(at: root) else {
            return await services.worktrees.remove(
                plan: steps,
                in: root,
                preferences: app.preferences(for: root),
                trash: trash
            )
        }
        // Re-checked after the unlink's await: a setup started meanwhile keeps the member.
        if member.snapshot.members.contains(where: { store.runsCommand(at: $0.path) }) {
            return RemovalResult(skipped: steps)
        }
        let result = await store.removeWorktrees(plan: steps, preferences: app.preferences(for: root), trash: trash)
        await store.refreshGit()
        return result
    }

    /// Why Delete both cannot run now.
    private enum BothBlocked: Error {
        case needsConfirmation
        case blocked(String)
    }

    /// The steps of every member, the other members first and this workspace last.
    private static func plans(of facts: DeleteFacts, choice: RemovalChoice) -> Result<[[RemovalStep]], BothBlocked> {
        var plans: [[RemovalStep]] = []
        var needsConfirmation = false
        for snapshot in facts.linkedMembers.map(\.snapshot) + [facts.snapshot] {
            switch snapshot.plan(choice) {
            case .success(.steps(let steps)):
                plans.append(steps)
            case .success(.needsConfirmation):
                needsConfirmation = true
            case .failure(let error):
                return .failure(.blocked(RemovalSnapshot.reason(error)))
            }
        }
        return needsConfirmation ? .failure(.needsConfirmation) : .success(plans)
    }

    /// Returns what got riskier in any member since `old` was shown, `nil` when nothing did.
    private static func change(of fresh: DeleteFacts, since old: DeleteFacts, choice: RemovalChoice) -> String? {
        if let change = fresh.snapshot.change(since: old.snapshot, choice: choice) { return change }
        for member in fresh.linkedMembers {
            let key = PathKey.normalized(member.removed.path)
            guard let before = old.linkedMembers.first(where: { PathKey.normalized($0.removed.path) == key }) else {
                return "\(member.repository) has a copy of it now."
            }
            if let change = member.snapshot.change(since: before.snapshot, choice: choice) {
                return "\(member.repository): \(change)"
            }
        }
        return nil
    }
}
