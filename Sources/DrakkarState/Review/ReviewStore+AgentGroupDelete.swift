import DrakkarCore
import DrakkarServices
import Foundation

/// What `delete_workspace` did to a workspace of several repositories, for the agent's answer.
struct AgentGroupDelete: Equatable {
    enum Outcome: Equatable {
        /// Every project went, and the folder with them.
        case deleted
        /// Some projects went; those in ``AgentGroupDelete/kept`` stay, and the folder with them.
        case partly(String)
        /// Nothing deleted, for this reason.
        case refused(String)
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
    /// Nothing is merged, and no dialog asks: what the Delete dialog would ask the user to confirm refuses
    /// instead, as does a working agent, a setup that runs, uncommitted changes or commits not in the branch a
    /// project was made from in any project, or synced files with edits not carried. The caller's own workspace
    /// is refused: the agent would delete the folder it runs in.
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
        guard let project, let group = project.workspaceGroup(of: workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace of several repositories.")
        }
        if isOwn(workspace, caller: caller) {
            return refuse(
                &report,
                "It is your own workspace, and Drakkar does not delete a workspace of several repositories from "
                    + "inside it yet. Ask the user to delete it in Drakkar's Review."
            )
        }
        if let open = openDialogName(of: workspace) {
            return refuse(&report, "\(workspace.name) is open in Review's \(open) dialog.")
        }
        let busy = busyAgents(in: workspace, besides: caller)
        if !busy.isEmpty {
            return refuse(&report, Self.busyRefusal(of: workspace, statuses: busy.map(\.displayStatus)))
        }
        if let running = Self.groupCommandRefusal(of: workspace, group: group, in: project) {
            return refuse(&report, running)
        }
        guard !isRunning else {
            return refuse(&report, "Review is running another merge, push or delete. Try again when it is done.")
        }
        guard let facts = await freshGroupDeleteFacts(of: workspace) else {
            var reason = "\(workspace.name) is gone."
            if case .failure(_, let detail)? = notice { reason = detail }
            report.outcome = .refused(reason)
            return report
        }
        if let reason = await Self.keeps(facts, in: project) { return refuse(&report, reason) }
        let choice = facts.defaultChoice
        if let first = facts.removals.first, first.snapshot.effective(choice).deleteBranch == .keep {
            report.keptBranch = first.removed.branch
        }
        notice = nil
        await runGroupDelete(facts, choice: choice)
        return outcome(of: facts, report: report)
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
        if let reason = unsavedWork(in: facts) ?? folderRefusal(of: facts) { return reason }
        return await uncarriedAgentFiles(of: facts, in: project)
    }

    /// Why a project's uncommitted files or commits its base lacks keep the workspace; `nil` when none do.
    private static func unsavedWork(in facts: GroupDeleteFacts) -> String? {
        for removal in facts.removals {
            let removed = removal.removed
            if !removed.uncommitted.isEmpty {
                let files = removed.uncommitted.sorted().joined(separator: ", ")
                return "Uncommitted files in \(removal.repository): \(files)."
            }
            if !removed.mergedIntoBase {
                return "\(removal.repository) has commits not merged into \(removal.base). Ask the user to delete "
                    + "it from Review, confirming the loss."
            }
        }
        return nil
    }

    /// Why what is in the workspace's folder keeps it from a Delete without the user; `nil` when nothing does.
    private static func folderRefusal(of facts: GroupDeleteFacts) -> String? {
        switch facts.outcome(for: facts.defaultChoice) {
        case .ready:
            break
        case .blocked(let reason):
            return reason
        case .needsConfirmation:
            return "Something in its folder would be lost or is in use. Ask the user to delete it from Review."
        }
        guard facts.keptFiles.isEmpty else {
            return "Files no project holds are in its folder: " + facts.keptFiles.joined(separator: ", ")
                + ". Ask the user to delete it from Review."
        }
        return nil
    }

    /// Why synced files with edits not carried keep the workspace; `nil` when none are.
    private static func uncarriedAgentFiles(of facts: GroupDeleteFacts, in project: ProjectStore) async -> String? {
        let folders = [facts.group.folder] + facts.group.members.map(\.worktree)
        for folder in Set(folders.map(\.standardizedFileURL)) {
            let edits = await ProjectStore.uncarriedAgentFiles(at: folder, in: project.services.agentFiles)
            switch edits {
            case .unreadable:
                return "Drakkar could not read whether its synced files hold edits. Ask the user to delete it from "
                    + "Review."
            case .files(let paths) where !paths.isEmpty:
                return "Synced files with edits not carried: " + paths.joined(separator: ", ")
                    + ". The user settles them in Drakkar's Review, under SYNCED FILES."
            case .files:
                continue
            }
        }
        return nil
    }

    /// What the Delete of `facts` did, read from the record that stays and Review's notice.
    private func outcome(of facts: GroupDeleteFacts, report: AgentGroupDelete) -> AgentGroupDelete {
        var report = report
        let names = facts.removals.map(\.repository)
        guard let rest = project?.app?.workspaceGroups.first(where: { $0.id == facts.group.id }) else {
            report.deleted = names
            report.outcome = .deleted
            return report
        }
        var reason = "It changed while the Delete started. Try again."
        if case .failure(_, let detail)? = notice { reason = detail }
        let stayed = Set(rest.members.map { PathKey.normalized($0.project) })
        report.kept = facts.removals.filter { stayed.contains(PathKey.normalized($0.projectRoot)) }.map(\.repository)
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
