import DrakkarModel
import Foundation

/// What a check of whether a workspace may go now looks at: each removal picks what it does not know already.
struct RemovalChecks: OptionSet {
    let rawValue: Int

    /// Review runs another merge, push or delete.
    static let reviewBusy = Self(rawValue: 1 << 0)
    /// A Merge or removal of the workspace runs (``WorkspaceRemovals/finishingByUser``).
    static let finishing = Self(rawValue: 1 << 1)
    /// A creation, removal, setup, full setup or teardown runs in one of its folders.
    static let running = Self(rawValue: 1 << 2)
    /// An agent in a tab of one of its folders works or waits.
    static let workingAgent = Self(rawValue: 1 << 3)
    /// A tab of the workspace holds more than agents that neither work nor wait.
    static let onlyIdleAgents = Self(rawValue: 1 << 4)
    /// A file open in the editor in one of its folders has edits not on disk.
    static let unsaved = Self(rawValue: 1 << 5)
}

extension WorkspaceRemovals {
    /// Why `workspace` may not be removed right now by `checks`; `nil` when none of them keeps it.
    ///
    /// Setups and tabs are read in the stores of this project's machine: a server's paths may be this Mac's too.
    ///
    /// - Parameters:
    ///   - workspace: Its row in this store.
    ///   - folders: The folders that go: its own, its copies', its projects' worktrees.
    ///   - group: The id of the workspace of several repositories it is, which a project being added to it keeps;
    ///     `nil` for any other.
    ///   - checks: What keeps it.
    ///   - agreedUnsaved: The unsaved files the user agreed to lose in a dialog that listed them.
    /// - Returns: The first reason that keeps it, or `nil` when it may go now.
    func removalHold(
        of workspace: WorkspaceModel,
        folders: [URL],
        group: UUID? = nil,
        checking checks: RemovalChecks,
        agreedUnsaved: Set<UUID> = []
    ) -> WorkspaceHold? {
        if checks.contains(.reviewBusy), delegate?.review?.isRunning == true { return .reviewBusy }
        if checks.contains(.finishing), finishingByUser.contains(PathKey.normalized(workspace.path)) {
            return .beingFinished
        }
        if let group, groups.isAddingProject(to: group) { return .addingProject }
        let stores = delegate?.machineHolders ?? (all: [], tabbed: [])
        if checks.contains(.running), let running = Self.running(in: folders, stores: stores.all) { return running }
        let keys = Set(folders.map(PathKey.normalized))
        if checks.contains(.workingAgent),
            stores.tabbed.contains(where: { ReviewStore.hasWorkingAgent(in: $0.model.tabs, at: keys) })
        {
            return .agentWorking
        }
        if checks.contains(.onlyIdleAgents), !onlyIdleAgents(in: workspace) { return .notOnlyIdleAgents }
        if checks.contains(.unsaved), let app {
            let count = app.deletesApp.unsavedCount(at: keys, agreed: agreedUnsaved)
            if count > 0 { return .unsavedFiles(count) }
        }
        return nil
    }

    /// What runs in one of `folders` as `stores` know it; `nil` when nothing does.
    private static func running(in folders: [URL], stores: [any RemovalHolder]) -> WorkspaceHold? {
        for folder in folders {
            let key = PathKey.normalized(folder)
            if stores.contains(where: { $0.removals.removingWorktrees.contains(key) }) { return .beingDeleted }
            let creating = { (store: any RemovalHolder) in
                store.workspace(at: folder).map(store.creations.isBeingCreated)
            }
            if stores.contains(where: { creating($0) == true }) { return .beingCreated }
            if stores.contains(where: { $0.setups.runsCommand(at: folder) }) { return .setupRunning }
        }
        return nil
    }
}

extension WorkspaceRemovals {
    /// Keeps what the teardowns of a removal ran in the run log, and notes that worktrees went.
    func noteRemoval(_ result: RemovalResult) {
        let removed = Set(
            result.steps.compactMap { done -> String? in
                if case .remove(let worktree, _, _) = done.step, !done.failed { return PathKey.normalized(worktree) }
                return nil
            }
        )
        for done in result.steps {
            guard case .teardown(let worktree) = done.step, let run = done.run else { continue }
            let key = PathKey.normalized(worktree)
            // A workspace's runs go with it; the teardown of one deleted stays with the project.
            if removed.contains(key) {
                let name = delegate.flatMap { project in project.workspace(at: worktree).map(project.toolName(of:)) }
                services.workspaceRuns.recordRemoved(
                    RemovedWorkspaceRun(workspace: name ?? worktree.lastPathComponent, run: run),
                    in: PathKey.normalized(model.project.root)
                )
            } else {
                services.workspaceRuns.record(run, as: .teardown, in: key)
            }
        }
        watch.noteWorkspacesChanged()
    }
}
