import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What `delete_workspace` did to a workspace of several repositories, for the agent's answer.
struct AgentGroupDelete: Equatable {
    enum Outcome: Equatable {
        /// Every project went, and the folder with them.
        case deleted
        /// Some projects went; those in ``AgentGroupDelete/kept`` stay, and the folder with them.
        case partly(String)
        /// The caller's own workspace, which goes once the caller's turn ends.
        case deletesAfterTurn
        /// Nothing deleted, for this reason.
        case refused(String)
        /// The host did not say how the Delete went: it may have run.
        case unknown
    }

    var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    var workspace: String
    /// The projects whose worktrees went, by name.
    var deleted: [String] = []
    /// The projects whose worktrees stay, by name.
    var kept: [String] = []
    /// The branch that stays in every project, as Settings say: `nil` when it goes with the workspace.
    var keptBranch: String?
}

extension ReviewStore {
    /// Deletes a workspace of several repositories for an agent's `delete_workspace` as Delete in Review does
    /// with its defaults: every project's worktree, then the folder, into one trash batch with Undo.
    ///
    /// This Mac's host runs it: nothing is merged, and no dialog asks: what the Delete dialog would ask the user to
    /// confirm refuses instead, as does a working agent, a setup that runs, uncommitted changes or commits not in the
    /// branch a project was made from in any project, or synced files with edits not carried. The caller's own
    /// workspace goes once its turn ends: deleting it now would end the call.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row in the folder's project.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, project by project.
    func deleteGroupForAgent(_ workspace: WorkspaceModel, caller: String) async -> AgentGroupDelete {
        var report = AgentGroupDelete(
            outcome: .refused(""),
            workspace: project?.toolName(of: workspace) ?? workspace.name
        )
        if let reason = agentRefusal(of: workspace, caller: caller) { return refuse(&report, reason) }
        guard let project, let group = project.workspaceGroup(of: workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace of several repositories.")
        }
        let own = isOwn(workspace, caller: caller)
        let key = PathKey.normalized(workspace.path)
        if !own {
            // The Add would keep the record of a workspace gone; while Delete holds it, no Add starts.
            if project.isAddingProject(to: group.id) {
                return refuse(&report, "A project is being added to it. Try again once that is done.")
            }
            guard project.finishingByUser.insert(key).inserted else {
                return refuse(&report, "It is being merged or removed right now. Try again when that is done.")
            }
            isRunning = true
        }
        defer {
            if !own {
                isRunning = false
                project.finishingByUser.remove(key)
            }
        }
        let ask = await deleteGroupInHost(workspace, group: group, caller: caller, confirmed: nil)
        return take(ask, of: workspace, group: group, caller: caller, report: report)
    }

    /// Why an agent's Delete of a workspace of several repositories does not start, by what only the window knows: a
    /// dialog or another agent there, Review busy, or a creation, removal or setup that runs in it; `nil` when it may.
    private func agentRefusal(of workspace: WorkspaceModel, caller: String) -> String? {
        if let reason = occupiedRefusal(of: workspace, besides: caller) { return reason }
        guard !isRunning else {
            return "Review is running another merge, push or delete. Try again when it is done."
        }
        guard let project, let group = project.workspaceGroup(of: workspace) else {
            return "\(workspace.name) is not a workspace of several repositories."
        }
        return Self.groupCommandRefusal(of: workspace, group: group, in: project)
    }

    /// The agent's answer of what became of its Delete of a workspace of several repositories, as `ask` tells.
    private func take(
        _ ask: GroupDeleteAsk,
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        caller: String,
        report: AgentGroupDelete
    ) -> AgentGroupDelete {
        var report = report
        switch ask {
        case .notAsked:
            if case .failure(_, let detail)? = notice { report.outcome = .refused(detail) }
        case .lost(.ended(let reason)):
            report.outcome = reason.map { .refused($0) } ?? .deleted
        case .lost(.unknown):
            report.outcome = .unknown
        case .lost(.notReached(let reason)):
            report.outcome = .refused(reason)
        case .done(let done):
            report.keptBranch = done.keptBranch
            switch done.outcome {
            case .deferred:
                // What the window knew at the ask: the host asks before the folders go once the turn is over.
                deferredInHost[caller] = DeferredInHost(
                    workspace: workspace,
                    tabs: Set(project?.tabs(for: workspace).map(\.id) ?? []),
                    target: "",
                    group: group
                )
                report.outcome = .deletesAfterTurn
            case .kept(let refusal):
                report.outcome = .refused(refusal.reason)
            case .removed(let removal):
                report = outcome(of: removal, report: report)
            }
        }
        return report
    }

    /// Why an agent's Delete of a workspace of several repositories does not run.
    struct GroupDeleteStop: Error {
        var reason: String
        /// True when Review's notice tells it already, with more than the reason.
        var told = false
    }

    /// Reads what an agent's Delete of a workspace of several repositories removes, through this Mac's host, and
    /// checks that nothing would be lost, run or asked about.
    func checkedGroupDelete(of workspace: WorkspaceModel) async -> Result<GroupDeleteFacts, GroupDeleteStop> {
        guard let project, let group = project.workspaceGroup(of: workspace) else {
            return .failure(GroupDeleteStop(reason: "\(workspace.name) is not a workspace of several repositories."))
        }
        if let running = Self.groupCommandRefusal(of: workspace, group: group, in: project) {
            return .failure(GroupDeleteStop(reason: running))
        }
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        guard let facts = await freshGroupDeleteFacts(of: workspace) else {
            if case .failure(_, let detail)? = notice { return .failure(GroupDeleteStop(reason: detail, told: true)) }
            return .failure(GroupDeleteStop(reason: "\(workspace.name) is gone."))
        }
        if let reason = await Self.keeps(facts, in: project) { return .failure(GroupDeleteStop(reason: reason)) }
        return .success(facts)
    }

    /// Leaves the caller's own workspace of several repositories to go once its turn ends.
    ///
    /// - Parameters:
    ///   - workspace: The caller's own workspace.
    ///   - caller: The agent whose turn's end deletes it.
    ///   - merged: True when the agent merged it first, false for a Delete by itself.
    func deferGroupDelete(_ workspace: WorkspaceModel, caller: String, merged: Bool) {
        let tabs = project.map { Set($0.tabs(for: workspace).map(\.id)) } ?? []
        deferredDeletes[caller] = DeferredDelete(workspace: workspace, facts: nil, tabs: tabs, merged: merged)
    }

    /// Deletes the workspace of several repositories its agent merged and asked to go once that agent's turn ended:
    /// the agent's Delete checks every project again, and what the user started since keeps it, with a notice of why.
    ///
    /// - Parameters:
    ///   - waiting: The Delete deferred to that turn's end.
    ///   - paneID: The pane whose turn ended (Stop).
    func runDeferredGroupDelete(_ waiting: DeferredDelete, paneID: String) async {
        guard let project else { return }
        let workspace = waiting.workspace
        let key = PathKey.normalized(workspace.path)
        guard !isRunning, project.finishingByUser.insert(key).inserted else {
            keep(workspace, "It is being merged or removed right now.", merged: waiting.merged)
            return
        }
        try? await Task.sleep(for: Self.turnSettle)
        // The Delete claims the workspace itself.
        project.finishingByUser.remove(key)
        // Re-check after the wait: the workspace may have gone, the agent may work again.
        guard isCurrent(workspace) else { return }
        if let reason = keepsAfterTurn(waiting, paneID: paneID) {
            keep(workspace, reason, merged: waiting.merged)
            return
        }
        guard !isRunning else {
            keep(workspace, "It is being merged or removed right now.", merged: waiting.merged)
            return
        }
        let facts: GroupDeleteFacts
        switch await checkedGroupDelete(of: workspace) {
        case .success(let read):
            facts = read
        case .failure(let refusal):
            keep(workspace, refusal.reason, merged: waiting.merged)
            return
        }
        notice = nil
        // The Delete's notice is rewritten once it ends: only the last take is shown.
        await holdingNotices {
            await runGroupDelete(facts, choice: facts.defaultChoice)
            // The strip under the agent's last answer says it went: a plain success has no notice, and none
            // offers Undo.
            if case .deleted(let title, let detail, let teardownFailed, let output, _)? = notice {
                notice =
                    !teardownFailed && detail.isEmpty
                    ? nil
                    : .deleted(title: title, detail: detail, teardownFailed: teardownFailed, output: output, undo: nil)
            }
        }
        if target != nil { reload() }
    }

    /// Why a setup, full setup, teardown, creation or removal running in the workspace keeps it; `nil` when
    /// none does.
    private static func groupCommandRefusal(
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        in project: ProjectStore
    ) -> String? {
        if project.isBeingCreated(workspace) { return "\(workspace.name) is still being created." }
        let folders = [group.folder] + group.members.map(\.worktree)
        let stores = project.app?.allStores ?? [project]
        for folder in folders {
            if stores.contains(where: { $0.removingWorktrees.contains(PathKey.normalized(folder)) }) {
                return "\(workspace.name) is being deleted already."
            }
            if stores.contains(where: { $0.runsFullSetup(at: folder) || $0.runsCommand(at: folder) }) {
                return "A setup or teardown is running in \(workspace.name). Try again once it ends."
            }
        }
        return nil
    }

    /// Why the Delete of `facts` would lose work or need the user; `nil` when it can run as is.
    private static func keeps(_ facts: GroupDeleteFacts, in project: ProjectStore) async -> String? {
        if let reason = facts.read.agentRefusal(facts.defaultChoice) { return reason }
        let folders = [facts.group.folder] + facts.group.members.map(\.worktree)
        var edits: [AgentFileEdits] = []
        for folder in Set(folders.map(\.standardizedFileURL)) {
            edits.append(await ProjectStore.uncarriedAgentFiles(at: folder, in: project.services.agentFiles))
        }
        return GroupRemovalRead.agentFilesRefusal(edits)
    }

    /// What the Delete of a workspace of several repositories did, read from the record that stays and Review's
    /// notice.
    private func outcome(of removal: GroupRemoval, report: AgentGroupDelete) -> AgentGroupDelete {
        var report = report
        let names = removal.projects.map { $0.standardizedFileURL.lastPathComponent }
        guard let rest = removal.group else {
            report.deleted = names
            report.outcome = .deleted
            return report
        }
        var reason = Self.changedMeanwhile
        if case .failure(_, let detail)? = notice { reason = detail }
        let stayed = Set(rest.members.map { PathKey.normalized($0.project) })
        report.kept = removal.projects.filter { stayed.contains(PathKey.normalized($0)) }
            .map { $0.standardizedFileURL.lastPathComponent }
        report.deleted = names.filter { !report.kept.contains($0) }
        report.outcome = report.deleted.isEmpty ? .refused(reason) : .partly(reason)
        return report
    }

    /// Refuses the Delete with a notice of why.
    private func refuse(_ report: inout AgentGroupDelete, _ reason: String) -> AgentGroupDelete {
        notice = .failure(title: "\(report.workspace) not deleted", detail: reason)
        report.outcome = .refused(reason)
        return report
    }
}
