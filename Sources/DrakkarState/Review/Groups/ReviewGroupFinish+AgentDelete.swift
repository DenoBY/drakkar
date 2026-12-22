import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ReviewGroupFinish {
    /// Runs the Delete of a workspace of several repositories an agent asked for in this Mac's host, under the id the
    /// window follows it by; what the host did.
    typealias HostGroupDeleteRun = @MainActor (GroupDeleteRequest, UUID) async throws(HostError) -> GroupDeleteDone

    /// Has this Mac's host delete a workspace of several repositories for an agent's `delete_workspace` as Delete in
    /// Review does with its defaults: every project's worktree, then the folder, into one trash batch with Undo; the
    /// caller's own once its turn ends.
    ///
    /// The host decides and words the answer. The window holds a workspace other than the caller's own for the Delete
    /// while it runs (Review busy, a project being added, the workspace being merged or removed), tells the host what
    /// only it knows and shows what the host did as its own Delete.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row in the folder's project.
    ///   - caller: The id of the calling agent's pane.
    ///   - ask: How the host is asked.
    /// - Returns: What the agent reads.
    func deleteGroupForAgent(_ workspace: WorkspaceModel, caller: String, ask: @escaping ReviewFinish.HostChangeAsk)
        async
        -> MCPToolResult
    {
        guard let project, let app, let group = project.groupFinishRecords.workspaceGroup(of: workspace) else {
            return await finish.deleteForAgent(workspace, caller: caller, ask: ask)
        }
        let name = project.toolName(of: workspace)
        let key = PathKey.normalized(workspace.path)
        let own = finish.isOwn(workspace, caller: caller)
        var facts = WorkspaceChangeFacts(workspace: key, hold: hold(workspace, in: project, group: group, own: own))
        let holds = facts.hold == nil && !own
        if holds {
            project.groupRemovals.finishingByUser.insert(key)
            isRunning = true
        }
        defer {
            if holds {
                isRunning = false
                project.groupRemovals.finishingByUser.remove(key)
            }
        }
        if facts.hold != nil { return await askHeld(facts, of: workspace, name: name, ask: ask) }
        let answered = HostDeleteAnswer()
        let undo = HostWorkspaceDeletes.seconds(of: app.trash.undo)
        let run: HostGroupDeleteRun = { request, id throws(HostError) in
            facts.delete = .group(GroupDeleteParams(request: request, id: id, undoSeconds: undo))
            let answer = try await ask(facts)
            answered.answer = answer
            guard case .groupDeleted(let done)? = answer.change else { throw .internal }
            return done
        }
        let asked = await deleteGroupInHost(workspace, group: group, caller: caller, confirmed: nil, run: run)
        switch asked {
        case .notAsked:
            // The window could not read what the Delete needs, or the workspace went: its notice says why.
            guard case .failure(_, let detail)? = notice else {
                return Self.groupNotDeleted(RemovalSnapshot.changedMeanwhile, name)
            }
            facts.hold = .kept(detail)
            return await askHeld(facts, of: workspace, name: name, ask: ask)
        case .lost(let lost):
            return Self.answer(lost, name)
        case .done(let done):
            if case .deferred = done.outcome {
                // What the window knew at the ask: the host asks before the folders go once the turn is over.
                finish.deferredInHost[caller] = DeferredInHost(
                    workspace: workspace,
                    tabs: Set(project.tabs(for: workspace).map(\.id)),
                    target: "",
                    group: group
                )
            }
            return answered.answer?.result ?? Self.groupNotDeleted(RemovalSnapshot.changedMeanwhile, name)
        }
    }

    /// Why the window does not hold the workspace of several repositories `workspace` for an agent's Delete: Review
    /// busy; for one other than the caller's own, the workspace being merged or removed or a project being added;
    /// `nil` when it may.
    private func hold(
        _ workspace: WorkspaceModel,
        in project: any ReviewGroupFinishProject,
        group: WorkspaceGroup,
        own: Bool
    ) -> WorkspaceChangeFacts.Hold? {
        // The Add would keep the record of a workspace gone; while Delete holds it, no Add starts.
        project.groupRemovals.removalHold(
            of: workspace,
            folders: [],
            group: own ? nil : group.id,
            checking: own ? .reviewBusy : [.reviewBusy, .finishing],
            agreedUnsaved: []
        ).map(WorkspaceChangeFacts.Hold.init)
    }

    /// The agent's answer to a Delete of the workspace of several repositories `name` whose answer was lost.
    private static func answer(_ lost: ReviewFinish.LostDelete, _ name: String) -> MCPToolResult {
        var report = AgentGroupDelete(outcome: .refused(""), workspace: name)
        switch lost {
        case .ended(let reason): report.outcome = reason.map { .refused($0) } ?? .deleted
        case .unknown: report.outcome = .unknown
        case .notReached(let reason): report.outcome = .refused(reason)
        }
        return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: report.isError)
    }

    /// Asks this Mac's host for an agent's Delete of a workspace of several repositories the window does not hold,
    /// which the host refuses; shows its notice.
    private func askHeld(
        _ facts: WorkspaceChangeFacts,
        of workspace: WorkspaceModel,
        name: String,
        ask: ReviewFinish.HostChangeAsk
    )
        async -> MCPToolResult
    {
        let answer: AgentToolAnswer
        do {
            answer = try await ask(facts)
        } catch {
            let reason = ErrorText.of(error)
            notice = .failure(title: "\(workspace.name) not deleted", detail: reason)
            return Self.groupNotDeleted(reason, name)
        }
        if case .groupDeleted(let done)? = answer.change, case .kept(let refusal) = done.outcome {
            notice = .failure(title: "\(workspace.name) not deleted", detail: refusal.notice)
        }
        return answer.result
    }

    /// The agent's answer to a Delete of the workspace of several repositories `name` that did not run, for `reason`.
    private static func groupNotDeleted(_ reason: String, _ name: String) -> MCPToolResult {
        let report = AgentGroupDelete(outcome: .refused(reason), workspace: name)
        return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: true)
    }
}
