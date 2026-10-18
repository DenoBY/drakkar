import DrakkarCore
import DrakkarServices
import Foundation

/// Who runs a merge: the Merge dialog, or an agent through `merge_workspace`.
enum MergeAsker {
    /// The Merge dialog shown as `generation`; closing it drops the merge's dialogs.
    case dialog(generation: Int)
    /// An agent, which gets the outcome as the tool's answer; the user sees the notices.
    ///
    /// `caller` is the id of its pane (`X-Drakkar-Agent`): its own working is the call itself.
    case agent(caller: String)
}

/// How a merge ended.
enum MergeEnd {
    /// Nothing merged, for the reason given; `nil` when the dialog closed or the workspace went meanwhile.
    case stopped(String?)
    /// Nothing merged: git's trial merge or the agent-file check found these conflicts.
    case conflicted(ConflictFacts)
    case merged(MergedWorkspace)
}

/// What followed a merge that went in.
struct MergedWorkspace {
    var deleted = false
    /// Why a Delete asked for after the merge kept the workspace; `nil` when it went, was not asked for,
    /// or the workspace went meanwhile.
    var kept: String?
    /// Agent files carried into the target.
    var agentFiles = 0
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    var stash: String?
}

/// Whether a Delete after a merge removed the workspace.
enum DeleteAfterMerge {
    case deleted
    /// Kept, for the reason given; `nil` when the workspace went meanwhile.
    case kept(String?)
}

/// What `merge_workspace` did, for the agent's answer.
struct AgentMerge {
    enum Outcome: Equatable {
        /// The branch went in: its commits, touching `files` files.
        case merged(commits: Int, files: Int)
        /// The branch was in the target already; at most its agent files were carried.
        case alreadyMerged
        /// Nothing merged: these files conflict; `withUncommittedChanges` when only the target's
        /// uncommitted changes are in the way.
        case conflict([ConflictFile], withUncommittedChanges: Bool)
        /// Nothing merged, for this reason.
        case refused(String)
    }

    var outcome: Outcome
    /// The workspace's name, `ws-3`.
    var workspace: String
    /// The branch it merges into.
    var target: String
    /// The folder of the workspace.
    var folder: URL
    /// Agent files carried into the target.
    var carried = 0
    /// Agent files left uncarried, with why.
    var notCarried: [AgentFileConflict] = []
    /// Agent files that got the target's lines between conflict markers, relative to ``folder``.
    var markers: [String] = []
    var deleted = false
    /// Why the workspace stayed although Delete was asked for.
    var kept: String?
    /// The stash commit the target's uncommitted changes stay in.
    var stash: String?
    /// Uncommitted files of the workspace, which a merge leaves out.
    var uncommitted: [String] = []
}

extension ReviewStore {
    /// Merges `workspace` for an agent's `merge_workspace` as Merge in Review does with its defaults: a
    /// merge commit with the prefilled message, the same checks before, the agent files carried after.
    ///
    /// No dialog opens: the user sees the same notices as after a Merge in Review. Where Review would
    /// ask, the safe side is taken: Delete keeps a workspace with anything the Merge dialog would have
    /// listed as lost. Agent files both sides changed in the same lines get the target's lines between
    /// conflict markers in the workspace, as Update project does, so the agent can settle them; until it
    /// does, merging again is refused. A workspace merged already only carries its agent files.
    ///
    /// - Parameters:
    ///   - workspace: The workspace to merge.
    ///   - deleteAfter: Deletes it, its branch and its tab afterwards when nothing would be lost.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, for the agent's answer.
    func mergeForAgent(_ workspace: WorkspaceModel, deleteAfter: Bool, caller: String) async -> AgentMerge {
        let into = mergeTarget(of: workspace)
        var report = AgentMerge(
            outcome: .refused(""),
            workspace: workspace.name,
            target: into.branch,
            folder: workspace.path
        )
        guard let project, canMerge(workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace: only workspaces merge.")
        }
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
        return await mergeClaimed(workspace, deleteAfter: deleteAfter, caller: caller, report: report)
    }

    /// Reads, checks and merges the workspace once it is claimed for the merge.
    private func mergeClaimed(_ workspace: WorkspaceModel, deleteAfter: Bool, caller: String, report: AgentMerge)
        async -> AgentMerge
    {
        var report = report
        let facts: MergeFacts
        do {
            guard let read = try await mergeFacts(of: workspace) else {
                return refuse(&report, "\(workspace.name) has no branch checked out.")
            }
            facts = read
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        report.target = facts.target
        report.uncommitted = facts.uncommittedInWorkspace
        if let reason = await refusal(of: facts) { return refuse(&report, reason) }
        // Nothing listed is agreed to be lost: a Delete afterwards keeps a workspace with uncommitted files.
        var agreed = facts
        agreed.uncommittedInWorkspace = []
        if facts.commits.isEmpty {
            return await carryMerged(agreed, deleteAfter: deleteAfter, caller: caller, report: report)
        }
        let asker = MergeAsker.agent(caller: caller)
        switch await merge(agreed, way: .mergeCommit, deleteAfter: deleteAfter, asker: asker) {
        case .stopped(let reason?):
            // The merge's own notice says why.
            report.outcome = .refused(reason)
            return report
        case .stopped(nil):
            return refuse(&report, "\(workspace.name) changed while the merge started. Try again.")
        case .conflicted(let conflict):
            return await conflicted(conflict, report: report)
        case .merged(let merged):
            report.outcome = .merged(commits: facts.commits.count, files: facts.fileCount)
            report.carried = merged.agentFiles
            report.deleted = merged.deleted
            report.kept = merged.kept
            report.stash = merged.stash
            if !merged.deleted { await markOpenConflicts(of: workspace, into: &report) }
            return report
        }
    }

    /// Returns why an agent's merge does not run: a parent with uncommitted changes, conflict markers
    /// left in the agent files, no commits of the workspace's own; `nil` when it runs.
    private func refusal(of facts: MergeFacts) async -> String? {
        let workspace = facts.workspace
        if let refusal = facts.refusal { return refusal.reason }
        if workspace.syncsAgentFiles, let project {
            let marked = await project.agentFilesWithMarkers(of: workspace)
            if !marked.isEmpty {
                return "Conflict markers are still in " + marked.joined(separator: ", ")
                    + ". Settle them, then merge again."
            }
        }
        // A workspace merged already only carries its agent files.
        guard facts.commits.isEmpty, !workspace.isMerged else { return nil }
        return facts.uncommittedInWorkspace.isEmpty
            ? "\(workspace.name) has no commits to merge."
            : "\(workspace.name) has no commits to merge, only uncommitted changes. Commit them first."
    }

    /// Refuses the merge with a notice of why.
    private func refuse(_ report: inout AgentMerge, _ reason: String) -> AgentMerge {
        notice = .failure(title: "\(report.workspace) not merged", detail: reason)
        report.outcome = .refused(reason)
        return report
    }

    /// Tells the conflicts nothing was merged for; agent files, when they alone stop it, get the target's
    /// lines between conflict markers for the agent to settle.
    private func conflicted(_ conflict: ConflictFacts, report: AgentMerge) async -> AgentMerge {
        var report = report
        report.outcome = .conflict(conflict.files, withUncommittedChanges: conflict.withUncommittedChanges)
        let agentFiles = conflict.files.filter(\.isAgentFile).map(\.path)
        // With code conflicts too nothing changes: the agent merges the target in first, then asks again.
        if !agentFiles.isEmpty, !conflict.files.contains(where: { !$0.isAgentFile }) {
            report.markers = await joinIntoWorkspace(agentFiles, of: conflict.workspace)
        }
        let names = conflict.files.map(\.path).joined(separator: ", ")
        var detail = "Can't merge cleanly into \(conflict.target): \(names)."
        if report.markers.isEmpty {
            detail += " Nothing changed."
        } else {
            detail +=
                " Nothing was merged; \(conflict.target)'s lines went into " + report.markers.joined(separator: ", ")
                + " between conflict markers."
        }
        notice = .failure(title: "\(conflict.workspace.name) not merged", detail: detail)
        return report
    }

    /// For a workspace merged already: carries its agent files that are not in the target yet, then
    /// deletes it when asked and nothing is left open.
    private func carryMerged(_ facts: MergeFacts, deleteAfter: Bool, caller: String, report: AgentMerge) async
        -> AgentMerge
    {
        var report = report
        report.outcome = .alreadyMerged
        guard let project else { return report }
        let workspace = facts.workspace
        // Files made from another base go nowhere: Review does not carry them either.
        if workspace.syncsAgentFiles, !workspace.agentFilesElsewhere,
            await project.uncarriedAgentFiles(of: workspace).keepsCopy || !workspace.agentFileConflicts.isEmpty
        {
            guard let carry = await project.carryAgentFiles(of: workspace, .toBase) else {
                var reason = "Its agent files were not carried."
                if case .failure(_, let detail)? = project.notice {
                    reason = "Its agent files were not carried: \(detail)"
                }
                report.outcome = .refused(reason)
                return report
            }
            report.carried = carry.carried.count
            await markOpenConflicts(of: workspace, into: &report)
        }
        guard deleteAfter, report.notCarried.isEmpty else { return report }
        notice = nil
        switch await deleteAfterMerge(.mergeCommit, facts: facts, asker: .agent(caller: caller)) {
        case .deleted:
            report.deleted = true
            if notice == nil {
                notice = .deleted(
                    title: "\(workspace.name) deleted",
                    detail: "",
                    teardownFailed: false,
                    output: nil,
                    undo: nil
                )
            }
        case .kept(let reason):
            report.kept = reason
        }
        await project.refreshGit()
        if target != nil { reload() }
        return report
    }

    /// Lists the agent files a carry into the target left open, and gives those both sides changed in
    /// the same lines the target's lines between conflict markers.
    private func markOpenConflicts(of workspace: WorkspaceModel, into report: inout AgentMerge) async {
        let open = workspace.agentFileConflicts.filter { $0.direction == .toBase }
        guard !open.isEmpty else { return }
        report.notCarried = open
        report.markers = await joinIntoWorkspace(
            open.filter { $0.reason == .bothChanged }.map(\.path),
            of: workspace
        )
    }

    /// Brings the target's lines of the text files among `paths` into the workspace between conflict
    /// markers, as Update project does.
    ///
    /// - Returns: The files that got them.
    private func joinIntoWorkspace(_ paths: [String], of workspace: WorkspaceModel) async -> [String] {
        guard let project else { return [] }
        let joinable = await project.joinableAgentFiles(paths, of: workspace)
        guard let open = await project.joinAgentFilesIntoCopy(joinable, of: workspace) else { return [] }
        let left = Set(open.map(\.path))
        return joinable.filter { !left.contains($0) }
    }
}
