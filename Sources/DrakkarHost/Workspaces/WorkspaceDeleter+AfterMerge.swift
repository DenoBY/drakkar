import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The merge of the engine's own a Delete follows: the Delete goes by the checks of a Delete after a merge, and what
/// changed in the workspace since the merge read it keeps it.
struct AfterMerge: Hashable, Sendable {
    /// The branch the merge went into: one the workspace merges into now that differs keeps it.
    var target: String
    /// True when the branch went in by a squash: it goes only at the tip that was squashed.
    var squashed: Bool
    /// The branch's tip the merge read.
    var tip: String?
    /// The branch's commits the merge took: a squash leaves them outside the target.
    var commits: Int
    /// The workspace's uncommitted files the asker agreed to lose: those the Merge dialog listed, none for an agent.
    var agreed: [String]
    /// True for the user's Merge in the Merge dialog: no check of what the asking agent has no say over (unsent notes,
    /// agents at work, uncommitted files), as the user saw the workspace and merged it.
    var byUser: Bool
}

// The Delete a merge asked for (Merge in Review with Delete after it, `merge_workspace` with `delete`): the merge went
// in, and the workspace goes only while nothing in it changed since the merge read it and nothing the merge did not
// agree to would be lost.
extension WorkspaceDeleter {
    /// Deletes the workspace `request` names after the merge `merge`: its synced agent files carried first, then the
    /// checks of a Delete after a merge, then the steps.
    ///
    /// - Parameters:
    ///   - request: The Delete.
    ///   - merge: The merge it follows.
    ///   - agents: What the engine knows of the agents there.
    ///   - undo: How long the client offers Undo; `nil` for the keeper's own.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace, `nil` once they retired.
    /// - Returns: What the removal did, or why the workspace stays, with what it carried.
    func deleteAfterMerge(
        _ request: WorkspaceDeleteRequest,
        _ merge: AfterMerge,
        agents: Agents,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteDone {
        var carried: CarriedAgentFiles?
        var done: DeleteDone
        switch await checkedAfterMerge(request, merge, agents: agents, carried: &carried) {
        case .failure(let refusal):
            done = DeleteDone(outcome: .kept(refusal), target: merge.target)
        case .success(let checked):
            done = DeleteDone(
                outcome: .kept(DeleteRefusal(reason: "")),
                keptBranch: checked.keptBranch,
                target: checked.destination.target.branch,
                folders: checked.snapshot.members.map(\.path)
            )
            done.outcome = await execute(
                checked,
                of: request,
                agents: agents,
                carried: &carried,
                agreedToStopAgents: merge.byUser,
                undo: undo,
                retire: retire
            )
        }
        done.carried = carried
        return done
    }

    /// Checks the Delete after `merge` as the window's did: synced agent files in conflict, for an agent's merge what
    /// the agent has no say over, what changed in the workspace since the merge read it, then what the removal would
    /// lose or stop.
    private func checkedAfterMerge(
        _ request: WorkspaceDeleteRequest,
        _ merge: AfterMerge,
        agents: Agents,
        carried: inout CarriedAgentFiles?
    ) async -> Result<Checked, DeleteRefusal> {
        let told = request.told
        let keep = { (reason: String) in Result<Checked, DeleteRefusal>.failure(DeleteRefusal(reason: reason)) }
        let destination: Destination
        do {
            destination = try await self.destination(of: request)
        } catch {
            return keep(RemovalReadError.message(of: error))
        }
        let target = destination.target
        // The work was measured against the branch the merge went into: one the workspace merges into now is another.
        guard target.branch == merge.target else { return keep(Self.destinationChanged) }
        if merge.byUser {
            let conflicts = await syncAgentFiles(of: request.workspace, to: destination, told: told, carried: &carried)
            if !conflicts.isEmpty {
                // SYNCED FILES in its Review shows the conflict and settles it.
                let files = conflicts.map(\.path).joined(separator: ", ")
                return keep("synced file conflict: \(files). Settle it in Review.")
            }
        } else if let reason = await keeps(
            request,
            to: destination,
            besides: request.caller,
            agents: agents,
            carried: &carried
        ) {
            return keep(reason)
        }
        var mergedTip = merge.squashed ? merge.tip : nil
        do {
            let status = try await git.status(in: request.workspace)
            guard let branch = status.branch else { return keep("\(told.name) has no branch checked out.") }
            let commits = try await git.commitCount("\(target.branch)..\(branch)", in: request.project)
            let changed = RemovalSnapshot.change(
                tip: merge.squashed ? merge.tip : nil,
                uncommitted: merge.agreed,
                nowUncommitted: status.changes.map(\.path),
                nowHead: status.head,
                nowCommits: commits,
                // After a merge commit or a rebase every commit of the branch is in the target; a squash copies them
                // into one new commit, so the branch's own commits stay outside it.
                unmerged: merge.squashed ? merge.commits : 0,
                target: target.branch
            )
            if let changed { return keep(changed) }
            // Every commit up to this tip is in the parent's branch or the base: nothing is lost with the branch there,
            // though `branch -d` checks the main checkout's.
            if !target.isMainCheckout, !merge.squashed { mergedTip = status.head }
        } catch {
            return keep(ErrorText.of(error))
        }
        let tabs = await tabFolders(of: request, agents: agents)
        return await removal(
            of: request,
            to: destination,
            mergedTip: mergedTip,
            agreed: merge.agreed,
            tabs: tabs,
            confirmingOwnWork: true
        )
    }

    /// Why a Delete stops when where the workspace's work goes changed since it was measured.
    static let destinationChanged = "Where it merges changed meanwhile."
}
