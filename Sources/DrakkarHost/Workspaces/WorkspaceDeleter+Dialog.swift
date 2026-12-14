import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The user's Delete of a workspace: the dialog shows what the engine reads, the user agrees to what it shows, and the
// Delete runs only while what it removes got no riskier since.
extension WorkspaceDeleter {
    /// Reads what the Delete dialog of the workspace `request` names shows, carrying its merged synced agent files to
    /// their base first, as the removal would.
    ///
    /// - Parameters:
    ///   - request: The Delete, asked for by the user.
    ///   - agents: What the engine knows of the agents there.
    /// - Returns: The dialog's facts, or why they could not be read.
    func dialogFacts(_ request: WorkspaceDeleteRequest, agents: Agents) async -> Result<
        DeleteDialogFacts, DeleteRefusal
    > {
        var carried: CarriedAgentFiles?
        let read = await dialogFacts(request, agents: agents, carried: &carried)
        return read.map { found in
            var facts = found.facts
            facts.carried = carried
            return facts
        }
    }

    /// Reads the dialog's facts as ``dialogFacts(_:agents:)`` does, adding what it carried to `carried`; returns where
    /// the work goes with them.
    private func dialogFacts(_ request: WorkspaceDeleteRequest, agents: Agents, carried: inout CarriedAgentFiles?)
        async -> Result<(facts: DeleteDialogFacts, destination: Destination), DeleteRefusal>
    {
        let told = request.told
        let destination: Destination
        do {
            destination = try await self.destination(of: request)
        } catch {
            return .failure(DeleteRefusal(reason: RemovalReadError.message(of: error)))
        }
        let target = destination.target.branch
        // A merged workspace's agent files go to its base before anything is read: only those left go with the folder.
        _ = await syncAgentFiles(of: request.workspace, to: destination, told: told, carried: &carried)
        let status: StatusSnapshot
        let commits: Int
        do {
            status = try await git.status(in: request.workspace)
            if let branch = status.branch {
                commits = try await git.commitCount("\(target)..\(branch)", in: request.project)
            } else {
                commits = 0
            }
        } catch {
            return .failure(DeleteRefusal(reason: ErrorText.of(error)))
        }
        var snapshot: RemovalSnapshot
        do {
            let tabs = await agents.tabFolders().union(told.tabFolders ?? [])
            snapshot = try await read(request, base: target, mergedTip: told.mergedTip, tabs: tabs)
            guard snapshot.targetMember != nil else { throw RemovalReadError.notListed }
            snapshot.squashedAtTip = try await squashedAtTip(
                snapshot,
                target: target,
                mergedTip: told.mergedTip,
                in: request
            )
        } catch {
            return .failure(DeleteRefusal(reason: RemovalReadError.message(of: error)))
        }
        // The branch Drakkar's hook made for an agent's copy is no branch of the user's: once merged it goes with the
        // copy (`-d`), whatever the setting for workspace branches says.
        var branchChoice = told.branchChoice
        if case .agent? = snapshot.targetMember?.kind, self.agents.isCopyBranch(status.branch ?? "") {
            branchChoice = .ifMerged
        }
        let facts = DeleteDialogFacts(
            snapshot: snapshot,
            branch: status.branch,
            tip: status.head,
            unmergedCommits: commits,
            target: target,
            lostAgentFiles: await lostAgentFiles(in: snapshot, to: destination, told: told),
            defaultChoice: RemovalChoice(deleteBranch: branchChoice)
        )
        return .success((facts, destination))
    }

    /// Deletes the workspace `request` names as the user confirmed it in the Delete dialog: everything is read again,
    /// and what got riskier since the dialog showed it, or what the choice does not agree to, waits for the user.
    ///
    /// No agent at work there keeps it, as the dialog showed them and the user went on.
    ///
    /// - Parameters:
    ///   - request: The Delete.
    ///   - confirmed: What the dialog showed and what the user agreed to.
    ///   - agents: What the engine knows of the agents there.
    ///   - undo: How long the client offers Undo.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace, `nil` once they retired.
    /// - Returns: What the removal did, or why the workspace stays, with what it waits for the user to agree to.
    func deleteConfirmed(
        _ request: WorkspaceDeleteRequest,
        _ confirmed: DeleteConfirmation,
        agents: Agents,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteDone {
        let keep = { (reason: String) in DeleteDone(outcome: .kept(DeleteRefusal(reason: reason))) }
        // The facts the client sent agree with the key they were given under: what changed since is measured against
        // what the dialog showed, not against what the client may have changed of it.
        guard let key = DeleteDialogFacts.key(snapshot: confirmed.snapshot, lostAgentFiles: confirmed.lostAgentFiles),
            key == confirmed.key
        else { return keep(Self.changedMeanwhile) }
        var carried: CarriedAgentFiles?
        var done: DeleteDone
        switch await dialogFacts(request, agents: agents, carried: &carried) {
        case .failure(let refusal):
            done = DeleteDone(outcome: .kept(refusal))
        case .success(let read):
            done = await deleteConfirmed(
                request,
                confirmed,
                read: read.facts,
                destination: read.destination,
                agents: agents,
                carried: &carried,
                undo: undo,
                retire: retire
            )
        }
        done.carried = carried
        return done
    }

    /// Checks what was read again against what the dialog showed, then runs the steps.
    private func deleteConfirmed(  // swiftlint:disable:this function_parameter_count
        _ request: WorkspaceDeleteRequest,
        _ confirmed: DeleteConfirmation,
        read fresh: DeleteDialogFacts,
        destination: Destination,
        agents: Agents,
        carried: inout CarriedAgentFiles?,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteDone {
        let choice = confirmed.choice
        let snapshot = fresh.snapshot
        let change =
            snapshot.change(since: confirmed.snapshot, choice: choice)
            ?? LostAgentFiles.change(fresh.lostAgentFiles, since: confirmed.lostAgentFiles)
        // Git does not see agent-file edits, so the plan cannot ask for them: the dialog's tick does.
        let unconfirmedFiles = !fresh.lostAgentFiles.isEmpty && !choice.confirmedLosingWork
        let plan = snapshot.plan(choice)
        var approval: DeleteApproval?
        if change != nil || unconfirmedFiles {
            approval = DeleteApproval(facts: fresh, change: change)
        } else if case .success(.needsConfirmation) = plan {
            approval = DeleteApproval(facts: fresh, change: nil)
        }
        if let approval {
            return DeleteDone(
                outcome: .kept(DeleteRefusal(reason: approval.change ?? Self.confirmFirst)),
                target: fresh.target,
                approval: approval
            )
        }
        guard case .success(.steps(let steps)) = plan, let removed = snapshot.targetMember else {
            return DeleteDone(
                outcome: .kept(DeleteRefusal(reason: RemovalSnapshot.refusal(of: plan, choice: choice))),
                target: fresh.target
            )
        }
        let checked = Checked(
            snapshot: snapshot,
            choice: choice,
            steps: steps,
            keptBranch: snapshot.effective(choice).deleteBranch == .keep ? removed.branch : nil,
            destination: destination
        )
        var done = DeleteDone(
            outcome: .kept(DeleteRefusal(reason: "")),
            keptBranch: checked.keptBranch,
            target: fresh.target,
            folders: snapshot.members.map(\.path)
        )
        // What agents left running there would run on in the trash: the dialog said Delete stops them first.
        done.stopped = await stopLeftBehind(in: snapshot, told: request.told)
        done.outcome = await execute(
            checked,
            of: request,
            agents: agents,
            carried: &carried,
            stoppedFirst: true,
            agreedToStopAgents: true,
            undo: undo,
            retire: retire
        )
        return done
    }

    /// Why a confirmed Delete waits when the choice does not agree to what the dialog shows.
    static let confirmFirst = "Confirm the work that would be lost and the worktrees in use first."

    /// Why a Delete stops when what the client says it showed is not what the engine read for it.
    static let changedMeanwhile = "It changed while the Delete started. Try again."
}
