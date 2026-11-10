import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What `delete_workspace` did, for the agent's answer.
struct AgentDelete: Equatable {
    enum Outcome: Equatable {
        case deleted
        /// The caller's own workspace, which goes once the caller's turn ends.
        case deletesAfterTurn
        /// Nothing deleted, for this reason.
        case refused(String)
    }

    var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    var workspace: String
    /// The branch that stays, as Settings say: `nil` when it goes with the workspace.
    var keptBranch: String?
    /// The programs agents left running there that Delete stopped first: `ugrep (pid 812)`.
    var stopped: [String] = []
    /// Those of them still running after Delete tried to stop them.
    var stillRunning: [String] = []
}

extension ReviewStore {
    /// Deletes `workspace` for an agent's `delete_workspace` as Delete in Review does with its defaults:
    /// the folder to the trash with Undo, the branch as Settings say, every agent of its tabs retired.
    ///
    /// Nothing is merged, and no dialog asks: what the Delete dialog would ask the user to confirm
    /// refuses instead, as does a working agent, a setup that runs, uncommitted changes, commits not in
    /// the branch it merges into, or agent files not carried. What agents of this Drakkar left running
    /// there is stopped as any Delete does. The caller's own workspace goes once its turn ends
    /// (``runDeferredDelete(afterTurnOf:)``).
    ///
    /// - Parameters:
    ///   - workspace: The workspace to delete.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, for the agent's answer.
    func deleteForAgent(_ workspace: WorkspaceModel, caller: String) async -> AgentDelete {
        var report = AgentDelete(outcome: .refused(""), workspace: project?.toolName(of: workspace) ?? workspace.name)
        guard let project, canMerge(workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace: only workspaces are deleted here.")
        }
        if let reason = occupiedRefusal(of: workspace, besides: caller) { return refuse(&report, reason) }
        if let running = Self.commandRefusal(of: workspace, in: project) { return refuse(&report, running) }
        guard !isRunning else {
            return refuse(&report, "Review is running another merge, push or delete. Try again when it is done.")
        }
        let key = PathKey.normalized(workspace.path)
        guard project.finishingByUser.insert(key).inserted else {
            return refuse(&report, "It is being merged or removed right now. Try again when that is done.")
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        return await deleteClaimed(workspace, caller: caller, report: report)
    }

    /// Why a setup, full setup or teardown that runs there keeps `workspace`, `nil` when none does.
    private static func commandRefusal(of workspace: WorkspaceModel, in project: ProjectStore) -> String? {
        if project.isBeingCreated(workspace) { return "\(workspace.name) is still being created." }
        if project.removingWorktrees.contains(PathKey.normalized(workspace.path)) {
            return "\(workspace.name) is being deleted already."
        }
        if project.runsFullSetup(at: workspace.path) {
            return "\(workspace.name)'s full setup is running. Try again once it ends."
        }
        if project.runsCommand(at: workspace.path) {
            return "\(workspace.name)'s setup or teardown is running. Try again once it ends."
        }
        return nil
    }

    /// Reads, checks and deletes the workspace once it is claimed for the Delete.
    private func deleteClaimed(_ workspace: WorkspaceModel, caller: String, report: AgentDelete) async -> AgentDelete {
        var report = report
        if isOwn(workspace, caller: caller) { return await deferInHost(workspace, caller: caller, report: report) }
        let checked: CheckedDelete
        switch await checkedDelete(of: workspace, caller: caller) {
        case .success(let found):
            checked = found
        case .failure(let refusal):
            guard refusal.told else { return refuse(&report, refusal.reason) }
            report.outcome = .refused(refusal.reason)
            return report
        }
        let removal = checked.removal
        let choice = removal.defaultChoice
        if removal.snapshot.effective(choice).deleteBranch == .keep { report.keptBranch = removal.branch }
        let snapshot = removal.snapshot
        // Stopped here rather than in the removal, so the answer can say how it went.
        (report.stopped, report.stillRunning) = await stopLeftBehind(in: snapshot)
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        guard await executeRemoval(checked.steps, of: workspace, snapshot: snapshot, choice: choice, askedBy: caller)
        else {
            // The removal stopped and its notice says why.
            var reason = "It changed while the Delete started. Try again."
            if case .failure(_, let detail)? = notice { reason = detail }
            if !report.stopped.isEmpty {
                reason +=
                    " What agents left running there was stopped first: " + report.stopped.joined(separator: ", ")
                    + "."
            }
            report.outcome = .refused(reason)
            return report
        }
        report.outcome = .deleted
        await project?.refreshGit()
        if target != nil { reload() }
        return report
    }

    /// Why an agent's Delete does not run.
    private struct CheckRefusal: Error {
        var reason: String
        /// True when its notice is shown already, with more than the reason.
        var told = false
    }

    /// What an agent's Delete removes once nothing keeps the workspace.
    private struct CheckedDelete {
        var removal: DeleteFacts
        var steps: [RemovalStep]
    }

    /// Reads what the Delete removes and checks that nothing would be lost or stopped unasked.
    private func checkedDelete(of workspace: WorkspaceModel, caller: String) async
        -> Result<CheckedDelete, CheckRefusal>
    {
        // As a Delete after a merge: agent files carried first, then what the agent has no say over.
        if let reason = await keepsBeforeDelete(workspace, asker: .agent(caller: caller)) {
            return .failure(CheckRefusal(reason: reason))
        }
        let merged: (squashed: Bool, tip: String?)
        switch await mergedState(of: workspace) {
        case .success(let read): merged = read
        case .failure(let refusal): return .failure(refusal)
        }
        let removal: DeleteFacts
        do {
            removal = try await deleteFacts(of: workspace, mergedTip: merged.tip)
        } catch {
            return .failure(CheckRefusal(reason: Self.removalMessage(error)))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return .failure(CheckRefusal(reason: "\(workspace.name) is gone.")) }
        if !removal.removed.uncommitted.isEmpty {
            let files = removal.removed.uncommitted.sorted().joined(separator: ", ")
            return .failure(CheckRefusal(reason: "Uncommitted files: \(files)."))
        }
        if case .kept(let reason?) = keepForAgentFiles(removal, merged: false) {
            return .failure(CheckRefusal(reason: reason, told: true))
        }
        let choice = removal.defaultChoice
        let plan = removal.snapshot.plan(choice)
        guard case .success(.steps(let steps)) = plan else {
            return .failure(CheckRefusal(reason: RemovalSnapshot.refusal(of: plan, choice: choice)))
        }
        return .success(CheckedDelete(removal: removal, steps: steps))
    }

    /// Reads whether every commit of the workspace's branch is in the branch it merges into, and the tip
    /// its branch may go at: refused when commits would be lost with it.
    private func mergedState(of workspace: WorkspaceModel) async
        -> Result<(squashed: Bool, tip: String?), CheckRefusal>
    {
        let into = mergeTarget(of: workspace)
        let facts: CopyFacts
        do {
            facts = try await copyFacts(of: workspace, base: into.branch)
        } catch {
            return .failure(CheckRefusal(reason: ProjectStore.message(of: error)))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return .failure(CheckRefusal(reason: "\(workspace.name) is gone.")) }
        let head = facts.status.head
        // A squash leaves the branch's commits outside the target: its tip is what went in.
        let squashed = workspace.mergedTip != nil && workspace.mergedTip == head && !facts.commits.isEmpty
        if !facts.commits.isEmpty, !squashed {
            let commits = ReviewNaming.plural(facts.commits.count, "commit", "commits")
            return .failure(
                CheckRefusal(
                    reason:
                        "\(workspace.name) has \(commits) not merged into \(into.branch). Ask the user to delete it "
                        + "from Review, confirming the loss."
                )
            )
        }
        // Every commit up to its tip is in the parent's branch or the base: nothing is lost with the branch there.
        return .success((squashed, squashed || !into.isMainCheckout ? head : workspace.mergedTip))
    }

    /// Leaves the caller's own workspace to this Mac's host, which deletes it once the caller's turn ends: deleting it
    /// now would end the call.
    ///
    /// The window checks first what only it knows and carries the agent files, with its notice; the host checks the
    /// Delete as one after a merge and again once the turn is over (``AppStore/listenForHostDeletes()``).
    private func deferInHost(_ workspace: WorkspaceModel, caller: String, report: AgentDelete) async -> AgentDelete {
        var report = report
        guard let project, let app = project.app else { return refuse(&report, "\(workspace.name) is gone.") }
        // As a Delete after a merge: agent files carried first, then what the agent has no say over.
        if let reason = await keepsBeforeDelete(workspace, asker: .agent(caller: caller)) {
            return refuse(&report, reason)
        }
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: caller)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        let answer: DeleteAnswer
        do {
            answer = try await app.hostDeletes.delete(request)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        switch answer {
        case .deferred(let keptBranch):
            report.keptBranch = keptBranch
            report.outcome = .deletesAfterTurn
            deferredInHost[caller] = DeferredInHost(
                workspace: workspace,
                tabs: Set(project.tabs(for: workspace).map(\.id)),
                target: request.told.target
            )
        case .refused(let refusal):
            showKept(report.workspace, refusal)
            report.outcome = .refused(refusal.reason)
        }
        return report
    }

    /// What this Mac's host needs of an agent's Delete of its own workspace that only the window knows.
    private func deleteRequest(of workspace: WorkspaceModel, caller: String) async throws -> WorkspaceDeleteRequest {
        guard let project, let app = project.app else { throw CancellationError() }
        let root = project.project.root
        let layout: WorktreeLayout
        if let known = project.worktreeLayout {
            layout = known
        } else {
            layout = try await project.services.worktrees.layout(for: root, settings: app.settings)
        }
        // The dialog counts unsent notes, the ones kept from the last launch too.
        await notesReady()
        let into = mergeTarget(of: workspace)
        let context = RemovalContext(project: project, base: into.branch)
        let told = DeleteTold(
            name: workspace.name,
            toolName: project.toolName(of: workspace),
            target: into.branch,
            targetIsMainCheckout: into.isMainCheckout,
            mergedTip: workspace.mergedTip,
            agentFilesBase: project.agentFilesBase(of: workspace),
            agentFilesBaseName: project.agentFilesBaseName(of: workspace),
            preferences: context.preferences,
            branchChoice: app.settings.defaultBranchChoice,
            agentTokens: app.agentTokens.sorted(),
            runningSetups: context.runningSetups,
            runningFullSetups: context.runningFullSetups.sorted(),
            unsentNotes: notes(of: workspace).count
        )
        return WorkspaceDeleteRequest(
            project: root,
            layout: layout,
            workspace: workspace.path,
            caller: caller,
            told: told
        )
    }

    /// Shows why an agent's Delete keeps `name`: with Open in Review when synced files keep it.
    func showKept(_ name: String, _ refusal: DeleteRefusal) {
        let title = Self.keptTitle(name, merged: false)
        if let files = refusal.agentFiles {
            notice = .keptAgentFiles(title: title, detail: refusal.reason, workspace: files.worktree, file: files.file)
        } else {
            notice = .failure(title: title, detail: refusal.reason)
        }
    }

    /// Refuses the Delete with a notice of why.
    private func refuse(_ report: inout AgentDelete, _ reason: String) -> AgentDelete {
        notice = .failure(title: "\(report.workspace) not deleted", detail: reason)
        report.outcome = .refused(reason)
        return report
    }
}
