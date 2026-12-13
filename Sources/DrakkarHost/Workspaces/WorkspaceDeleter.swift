import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A Delete an agent asked for of its own workspace, waiting for the end of the agent's turn.
struct DeferredDelete: Sendable {
    var request: WorkspaceDeleteRequest
    /// True when its branch got into its target by a squash: the branch goes only at the tip the squash took.
    var squashed: Bool
    /// Its branch's tip at the ask.
    var tip: String?
    /// Its commits not in its target at the ask: a squash leaves them there.
    var commits: Int
}

/// Checks and runs the Delete of a workspace its own agent asked for, on the host's machine, by the rules of a Delete
/// after a merge: nothing the Delete dialog would ask the user to confirm goes, and what changed since the ask keeps
/// the workspace.
///
/// What only a client knows comes with the request (``DeleteTold``); what the engine knows of its agents comes with
/// each step (``Agents``).
struct WorkspaceDeleter: Sendable {
    let git: CLIGitClient
    let inventory: DiskWorktreeInventory
    let occupancy: any WorktreeOccupancy
    let leftBehind: any LeftBehindProcesses
    let remover: any WorkspaceRemover
    let agentFiles: AgentFilesSync
    let settings: WorkspaceSettingsDisk
    let agents: AgentRegistry
    let trash: EngineTrash
    /// The engine's own maker: removes Drakkar's copies from the folder of a workspace whose root is no repository, and
    /// links the root's files into the folder of a workspace of several repositories again when it stays.
    let ownFolders: DiskWorkspaceMaker
    let log: DrakkarLog

    /// What the engine knows of the agents of the folders a Delete takes.
    struct Agents: Sendable {
        /// Returns the statuses of the agents of the folders that work or wait, the pane named left out.
        var busy: @Sendable (_ folders: Set<String>, _ besides: String?) async -> [AgentStatus]
        /// Returns the normalized paths of the folders panes are placed in: a client's tab in a copy inside the
        /// workspace is another agent's work.
        var tabFolders: @Sendable () async -> Set<String>
    }

    /// What a Delete read, and the steps it runs.
    struct Checked: Sendable {
        var snapshot: RemovalSnapshot
        var choice: RemovalChoice
        var steps: [RemovalStep]
        /// The branch that stays, `nil` when it goes.
        var keptBranch: String?
        /// Where the workspace's work goes, as it was read for these steps.
        var destination: Destination
    }

    // MARK: - The ask

    /// Checks what the Delete of the workspace `request` names would lose or stop now, as the window's agent Delete
    /// did.
    ///
    /// - Parameters:
    ///   - request: The Delete asked for.
    ///   - agents: What the engine knows of the agents there.
    /// - Returns: The Delete to keep until the caller's turn is over with the branch it keeps, as Settings say (`nil`
    ///   when the branch goes with the workspace), or why it does not run.
    func check(_ request: WorkspaceDeleteRequest, agents: Agents) async
        -> Result<(deferred: DeferredDelete, keptBranch: String?), DeleteRefusal>
    {
        // The client carried them with its notice right before it asked.
        var carried: CarriedAgentFiles?
        return await checked(request, agents: agents, carried: &carried).map { ($0.deferred, $0.checked.keptBranch) }
    }

    /// Checks the Delete of the workspace `request` names as ``check(_:agents:)`` does, adding what it carried of the
    /// workspace's agent files to `carried`; returns what it read with the steps to run.
    private func checked(_ request: WorkspaceDeleteRequest, agents: Agents, carried: inout CarriedAgentFiles?) async
        -> Result<(deferred: DeferredDelete, checked: Checked), DeleteRefusal>
    {
        let workspace = request.workspace
        let told = request.told
        let destination: Destination
        do {
            destination = try await self.destination(of: request)
        } catch {
            return .failure(DeleteRefusal(reason: Self.removalMessage(error)))
        }
        let target = destination.target
        let caller = request.caller
        if let reason = await keeps(request, to: destination, besides: caller, agents: agents, carried: &carried) {
            return .failure(DeleteRefusal(reason: reason))
        }
        let status: StatusSnapshot
        let commits: Int
        do {
            status = try await git.status(in: workspace)
            guard let branch = status.branch else {
                return .failure(DeleteRefusal(reason: "\(told.name) has no branch checked out."))
            }
            commits = try await git.commitCount("\(target.branch)..\(branch)", in: request.project)
        } catch {
            return .failure(DeleteRefusal(reason: Self.message(of: error)))
        }
        let head = status.head
        // A squash leaves the branch's commits outside the target: its tip is what went in.
        let squashed = told.mergedTip != nil && told.mergedTip == head && commits > 0
        if commits > 0, !squashed {
            let counted = TranscriptPhrase.plural(commits, "commit", "commits")
            return .failure(
                DeleteRefusal(
                    reason: "\(told.name) has \(counted) not merged into \(target.branch). Ask the user to delete it "
                        + "from Review, confirming the loss."
                )
            )
        }
        // Every commit up to its tip is in the parent's branch or the base: nothing is lost with the branch there.
        let mergedTip = squashed || !target.isMainCheckout ? head : told.mergedTip
        let checked: Checked
        let tabs = await tabFolders(of: request, agents: agents)
        switch await removal(of: request, to: destination, mergedTip: mergedTip, agreed: [], tabs: tabs) {
        case .success(let found): checked = found
        case .failure(let refusal): return .failure(refusal)
        }
        let deferred = DeferredDelete(request: request, squashed: squashed, tip: head, commits: commits)
        return .success((deferred, checked))
    }

    // MARK: - Now

    /// Deletes the workspace `request` names now, as an agent asks for one other than its own: the checks of the ask,
    /// then the steps, with what agents left running there stopped before the last re-checks, so a Delete kept by
    /// them still tells it stopped those.
    ///
    /// - Parameters:
    ///   - request: The Delete asked for.
    ///   - agents: What the engine knows of the agents there.
    ///   - undo: How long the client offers Undo; `nil` for the keeper's own.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace by what only it knows, `nil` once they retired.
    /// - Returns: What the removal did, or why the workspace stays, with what it stopped and carried.
    func deleteNow(
        _ request: WorkspaceDeleteRequest,
        agents: Agents,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteDone {
        var carried: CarriedAgentFiles?
        var done: DeleteDone
        switch await checked(request, agents: agents, carried: &carried) {
        case .failure(let refusal):
            done = DeleteDone(outcome: .kept(refusal))
        case .success(let found):
            let checked = found.checked
            done = DeleteDone(
                outcome: .kept(DeleteRefusal(reason: "")),
                keptBranch: checked.keptBranch,
                target: checked.destination.target.branch,
                folders: checked.snapshot.members.map(\.path)
            )
            // What agents left running there would run on in the trash: stopped after the checks and before the
            // last re-checks, so a Delete kept there still tells it stopped them.
            done.stopped = await stopLeftBehind(in: checked.snapshot, told: request.told)
            done.outcome = await execute(
                checked,
                of: request,
                agents: agents,
                carried: &carried,
                stoppedFirst: true,
                undo: undo,
                retire: retire
            )
        }
        done.carried = carried
        return done
    }

    // MARK: - The end of the turn

    /// Deletes the workspace `deferred` names once its agent's turn is over, after the same checks as a Delete after a
    /// merge: what changed since the ask keeps it.
    ///
    /// - Parameters:
    ///   - deferred: The Delete.
    ///   - agents: What the engine knows of the agents there.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace by what only it knows, `nil` once they retired.
    /// - Returns: What the removal did, or why the workspace stays, with what it carried of the workspace's agent files
    ///   whether it ran or not and the branch it measured the work against.
    func run(
        _ deferred: DeferredDelete,
        agents: Agents,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> Ran {
        var carried: CarriedAgentFiles?
        var target: String?
        let outcome = await runChecked(deferred, agents: agents, carried: &carried, target: &target, retire: retire)
        return Ran(outcome: outcome, carried: carried, target: target)
    }

    /// What a Delete at the end of a turn did.
    struct Ran: Sendable {
        var outcome: DeleteEnded.Outcome
        var carried: CarriedAgentFiles?
        /// The branch the work was measured against, as the engine read it at the turn's end; `nil` before it did.
        var target: String?
    }

    private func runChecked(
        _ deferred: DeferredDelete,
        agents: Agents,
        carried: inout CarriedAgentFiles?,
        target measuredAgainst: inout String?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteEnded.Outcome {
        let request = deferred.request
        let told = request.told
        let keep = { (reason: String) in DeleteEnded.Outcome.kept(DeleteRefusal(reason: reason)) }
        // Read again: its parent may have gone or moved to another branch since the ask.
        let destination: Destination
        do {
            destination = try await self.destination(of: request)
        } catch {
            return keep(Self.removalMessage(error))
        }
        let target = destination.target
        measuredAgainst = target.branch
        // The agent's turn is over: it counts like any other agent there, should it work again.
        if let reason = await keeps(request, to: destination, besides: nil, agents: agents, carried: &carried) {
            return keep(reason)
        }
        let squash = deferred.squashed
        var mergedTip = squash ? deferred.tip : nil
        do {
            let status = try await git.status(in: request.workspace)
            // Commits on a detached HEAD would be lost with the folder: none can be counted against the target.
            guard let branch = status.branch else { return keep("\(told.name) has no branch checked out.") }
            let commits = try await git.commitCount("\(target.branch)..\(branch)", in: request.project)
            let changed = RemovalSnapshot.change(
                tip: squash ? deferred.tip : nil,
                uncommitted: [],
                nowUncommitted: status.changes.map(\.path),
                nowHead: status.head,
                nowCommits: commits,
                // After a merge commit every commit of the branch is in the target; a squash copies them into one
                // new commit, so the branch's own commits stay outside it.
                unmerged: squash ? deferred.commits : 0,
                target: target.branch
            )
            if let changed { return keep(changed) }
            // Every commit up to this tip is in the parent's branch or the base: nothing is lost with the branch there,
            // though `branch -d` checks the main checkout's.
            if !target.isMainCheckout, !squash { mergedTip = status.head }
        } catch {
            return keep(Self.message(of: error))
        }
        let checked: Checked
        // Only where panes are now: the client's tabs at the ask may have closed since, and it answers for its own
        // before the folders go.
        let tabs = await agents.tabFolders()
        switch await removal(
            of: request,
            to: destination,
            mergedTip: mergedTip,
            agreed: [],
            tabs: tabs,
            confirmingOwnWork: true
        ) {
        case .success(let found): checked = found
        case .failure(let refusal): return .kept(refusal)
        }
        return await execute(checked, of: request, agents: agents, carried: &carried, retire: retire)
    }

    /// Runs the steps of a checked Delete: what agents left running there stops, the clients retire the tabs, the
    /// folders go to the trash, which purges them once the Undo window closes.
    ///
    /// - Parameters:
    ///   - checked: What the Delete read, and its steps.
    ///   - request: The Delete.
    ///   - agents: What the engine knows of the agents there.
    ///   - carried: Gets what the Delete carried of the workspace's agent files.
    ///   - stoppedFirst: True when what agents left running there was stopped already, before these re-checks.
    ///   - agreedToStopAgents: True when the user agreed in the Delete dialog to stop the agents at work there.
    ///   - undo: How long the client offers Undo; `nil` for the keeper's own.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace, `nil` once they retired.
    /// - Returns: What the removal did, or why the workspace stays.
    func execute(
        _ checked: Checked,
        of request: WorkspaceDeleteRequest,
        agents: Agents,
        carried: inout CarriedAgentFiles?,
        stoppedFirst: Bool = false,
        agreedToStopAgents: Bool = false,
        undo: Duration? = nil,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> DeleteEnded.Outcome {
        let told = request.told
        let snapshot = checked.snapshot
        let folders = snapshot.members.map(\.path)
        let keys = Set(folders.map(PathKey.normalized))
        // Unless a dialog agreed to stop an agent: read right before the tabs retire, as a prompt typed since the
        // checks would start a turn there.
        if !agreedToStopAgents, !(await agents.busy(keys, nil)).isEmpty {
            return .kept(DeleteRefusal(reason: "An agent in it is working."))
        }
        let batch = UUID()
        if let kept = await retire(folders, batch) { return .kept(DeleteRefusal(reason: kept)) }
        // Re-check after await: the parent may have gone or moved to another branch while the clients answered, and
        // the files carried and the branch verified go where the work goes now.
        let destination: Destination
        do {
            destination = try await self.destination(of: request)
        } catch {
            return .kept(DeleteRefusal(reason: Self.removalMessage(error)))
        }
        if destination != checked.destination {
            return .kept(DeleteRefusal(reason: "Where it merges changed meanwhile."))
        }
        // What a client keeps the workspace for was asked first: nothing is carried or stopped for a workspace that
        // stays. A merged workspace's agent files go to its base before the folder does.
        _ = await syncAgentFiles(of: request.workspace, to: destination, told: told, carried: &carried)
        // What agents left running there would run on in the trash.
        if !stoppedFirst { _ = await stopLeftBehind(in: snapshot, told: told) }
        let verifiedIn = snapshot.forcesVerifiedTip(checked.choice) ? destination.target.branch : nil
        var trash = TrashRequest(
            root: request.layout.root,
            batch: batch,
            mergedInto: verifiedIn,
            branchTips: snapshot.branchTips
        )
        trash.workspaceName = told.toolName
        let result = await remover.remove(
            plan: checked.steps,
            in: request.project,
            preferences: told.preferences,
            trash: trash,
            projects: nil
        )
        await self.trash.keep(result.trashed, batch: batch, undo: undo)
        return .removed(result: result, batch: batch)
    }

    /// Stops what agents of the client left running in the folders `snapshot` read, and returns once they ended.
    ///
    /// - Returns: Each process stopped, with whether it still runs.
    func stopLeftBehind(in snapshot: RemovalSnapshot, told: DeleteTold) async -> [StoppedProcess] {
        await stopLeftBehind(in: snapshot, tokens: told.agentTokens)
    }

    /// Stops what agents carrying one of `tokens` left running in the folders `snapshot` read, and returns once they
    /// ended.
    ///
    /// - Returns: Each process stopped, with whether it still runs.
    func stopLeftBehind(in snapshot: RemovalSnapshot, tokens: [String]) async -> [StoppedProcess] {
        let found = snapshot.leftBehind
        guard !found.isEmpty, !tokens.isEmpty else { return [] }
        let running = await leftBehind.stop(
            Set(found.map(\.pid)),
            carrying: DrakkarEnvironment.token,
            oneOf: Set(tokens)
        )
        return found.map { StoppedProcess(pid: $0.pid, name: $0.name, stillRunning: running.contains($0.pid)) }
    }

    // MARK: - Checks

    /// Why the workspace stays before anything is read of its removal: its agent files in conflict, unsent review
    /// notes, an agent other than `besides` at work there, uncommitted files.
    func keeps(
        _ request: WorkspaceDeleteRequest,
        to destination: Destination,
        besides: String?,
        agents: Agents,
        carried: inout CarriedAgentFiles?
    ) async -> String? {
        let told = request.told
        let conflicts = await syncAgentFiles(of: request.workspace, to: destination, told: told, carried: &carried)
        if !conflicts.isEmpty {
            // SYNCED FILES in its Review shows the conflict and settles it.
            return "synced file conflict: \(conflicts.map(\.path).joined(separator: ", ")). Settle it in Review."
        }
        if told.unsentNotes > 0 {
            return "It has " + TranscriptPhrase.plural(told.unsentNotes, "unsent review note", "unsent review notes")
                + "."
        }
        if !(await agents.busy([PathKey.normalized(request.workspace)], besides)).isEmpty {
            return "An agent in it is working."
        }
        do {
            let nested = try await nestedCopies(of: request)
            let status = try await git.status(in: request.workspace).excluding(nested: nested)
            let files = status.changes.map(\.path)
            guard files.isEmpty else { return "Uncommitted files: " + files.sorted().joined(separator: ", ") + "." }
        } catch {
            return Self.message(of: error)
        }
        return nil
    }

    /// Reads what the Delete removes with `mergedTip` and checks that nothing in it would be lost or stopped unasked.
    ///
    /// - Parameters:
    ///   - request: The Delete.
    ///   - destination: Where the workspace's work goes.
    ///   - mergedTip: A tip of its branch known to be in its target.
    ///   - agreed: The workspace's uncommitted files the asker agreed to lose.
    ///   - tabs: The normalized paths of the folders tabs are open in: where panes are placed, at the ask with the
    ///     client's tab folders too.
    ///   - confirmingOwnWork: Plans with the workspace's own work agreed to, as a Delete after a merge does.
    /// - Returns: What it read with the steps to run, or why it does not run.
    func removal(
        of request: WorkspaceDeleteRequest,
        to destination: Destination,
        mergedTip: String?,
        agreed: [String],
        tabs: Set<String>,
        confirmingOwnWork: Bool = false
    ) async -> Result<Checked, DeleteRefusal> {
        let told = request.told
        var snapshot: RemovalSnapshot
        do {
            snapshot = try await read(request, base: destination.target.branch, mergedTip: mergedTip, tabs: tabs)
        } catch {
            return .failure(DeleteRefusal(reason: Self.removalMessage(error)))
        }
        guard let removed = snapshot.targetMember else {
            return .failure(DeleteRefusal(reason: Self.removalMessage(RemovalReadError.notListed)))
        }
        let unseen = Set(removed.uncommitted).subtracting(agreed)
        if !unseen.isEmpty {
            let files = unseen.sorted().joined(separator: ", ")
            let reason = confirmingOwnWork ? "New uncommitted files: \(files)" : "Uncommitted files: \(files)."
            return .failure(DeleteRefusal(reason: reason))
        }
        do {
            snapshot.squashedAtTip = try await squashedAtTip(
                snapshot,
                target: destination.target.branch,
                mergedTip: mergedTip,
                in: request
            )
        } catch {
            return .failure(DeleteRefusal(reason: Self.message(of: error)))
        }
        let lost = await lostAgentFiles(in: snapshot, to: destination, told: told)
        if !lost.isEmpty {
            let shown = LostAgentFiles.shown(lost)
            return .failure(
                DeleteRefusal(
                    reason: LostAgentFiles.keepReason(lost),
                    agentFiles: KeptAgentFiles(worktree: shown?.worktree ?? request.workspace, file: shown?.paths.first)
                )
            )
        }
        var choice = RemovalChoice(deleteBranch: told.branchChoice)
        if confirmingOwnWork { choice = snapshot.confirmingOwnWork(choice) }
        let plan = snapshot.plan(choice)
        guard case .success(.steps(let steps)) = plan else {
            return .failure(DeleteRefusal(reason: RemovalSnapshot.refusal(of: plan, choice: choice)))
        }
        let keptBranch = snapshot.effective(choice).deleteBranch == .keep ? removed.branch : nil
        return .success(
            Checked(
                snapshot: snapshot,
                choice: choice,
                steps: steps,
                keptBranch: keptBranch,
                destination: destination
            )
        )
    }

    /// The normalized paths of the folders tabs are open in at the ask: where the engine placed panes, and where the
    /// client that asked has tabs, as one opened just before the ask may not be placed yet.
    func tabFolders(of request: WorkspaceDeleteRequest, agents: Agents) async -> Set<String> {
        await agents.tabFolders().union(request.told.tabFolders ?? [])
    }

    /// Reads the worktrees the Delete of the workspace `request` names takes.
    func read(_ request: WorkspaceDeleteRequest, base: String, mergedTip: String?, tabs: Set<String>)
        async throws -> RemovalSnapshot
    {
        let told = request.told
        let settings = settings
        let agents = agents
        let remover = remover
        var reader = RemovalReader(
            root: request.project,
            inventory: inventory,
            occupancy: occupancy,
            leftBehind: leftBehind,
            git: git,
            rootLinks: { paths, folder, root in await remover.rootLinks(among: paths, in: folder, root: root) },
            teardown: {
                let files = await settings.files(of: request.project, copyListFiles: agents.copyListFiles)
                return ProjectWorkspaceSettings.read(files, preferences: told.preferences, agents: agents).teardown
            },
            base: base
        )
        reader.runningSetups = told.runningSetups
        reader.runningFullSetups = Set(told.runningFullSetups)
        reader.agentTokens = Set(told.agentTokens)
        reader.tabPaths = tabs
        return try await reader.snapshot(of: request.workspace, layout: request.layout, mergedTip: mergedTip)
    }

    /// True when the workspace is at a tip verified merged while the main checkout's branch lacks its commits:
    /// "when merged" deletes its branch with `-D` then, as `branch -d` would refuse it.
    func squashedAtTip(
        _ snapshot: RemovalSnapshot,
        target: String,
        mergedTip: String?,
        in request: WorkspaceDeleteRequest
    ) async throws -> Bool {
        guard let removed = snapshot.targetMember, let branch = removed.branch else { return false }
        let main = snapshot.worktrees.first { $0.kind == .main }?.worktree.branch ?? "HEAD"
        let verifiedTip = mergedTip ?? (target != main && removed.mergedIntoBase ? removed.head : nil)
        guard let verifiedTip, removed.head == verifiedTip, removed.uniqueCommits == 0 else { return false }
        return try await git.commitCount("\(main)..\(branch)", in: request.project) > 0
    }

    /// The agent-file edits the removal loses, worktree by worktree in removal order, merged ones carried first.
    func lostAgentFiles(in snapshot: RemovalSnapshot, to destination: Destination, told: DeleteTold) async
        -> [LostAgentFiles]
    {
        var lost: [LostAgentFiles] = []
        for member in snapshot.members {
            let isTarget = snapshot.isTarget(member)
            let base: AgentFilesBase
            let name: String
            if isTarget {
                guard let own = destination.agentFilesBase else { continue }
                base = own
                name = told.agentFilesBaseName ?? destination.target.name
            } else {
                // An agent's copy inside goes back to the workspace it was made from.
                guard await agentFiles.record(of: member.path) != nil, let target = snapshot.targetMember else {
                    continue
                }
                base = AgentFilesBase(folder: target.path, ref: target.branch ?? target.head ?? "HEAD")
                name = told.name
            }
            _ = await agentFiles.check(member.path, base: base, mergedTip: isTarget ? told.mergedTip : nil)
            let edits = await AgentFileEdits.uncarried(at: member.path, in: agentFiles)
            guard edits.keepsCopy else { continue }
            lost.append(
                LostAgentFiles(worktree: member.path, name: member.name, isTarget: isTarget, edits: edits, base: name)
            )
        }
        return lost
    }

    /// Checks the workspace's agent files and carries them when its branch was merged, adding what it carried to
    /// `carried`; returns the conflicts left open, none when its files are not synced or the check failed.
    func syncAgentFiles(
        of workspace: URL,
        to destination: Destination,
        told: DeleteTold,
        carried: inout CarriedAgentFiles?
    ) async -> [AgentFileConflict] {
        guard let base = destination.agentFilesBase else { return [] }
        switch await agentFiles.check(workspace, base: base, mergedTip: told.mergedTip) {
        case .elsewhere(let conflicts), .unchanged(let conflicts): return conflicts
        case .carried(let carry):
            carried = CarriedAgentFiles(
                carry: carried.map { $0.carry.followed(by: carry) } ?? carry,
                base: base.folder
            )
            return carry.conflicts
        case .notSynced, .unreadRecord, .failed: return []
        }
    }

    /// The paths of the worktrees nested in the workspace, relative to it: their files are not its own.
    func nestedCopies(of request: WorkspaceDeleteRequest) async throws -> [String] {
        let listed = try await inventory.inventory(
            of: request.project,
            legacyFolder: request.layout.legacyFolder,
            drakkarRoot: request.layout.root
        )
        let key = PathKey.normalized(request.workspace)
        return listed.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
    }

    /// Why a Delete could not read what it removes.
    static func removalMessage(_ error: any Error) -> String {
        switch error {
        case RemovalReadError.notListed: "git no longer lists it. Forget it from the sidebar instead."
        case RemovalReadError.unchecked: "Not connected — couldn't check what runs in it."
        case RemovalReadError.plan(let reason): RemovalSnapshot.reason(reason)
        default: message(of: error)
        }
    }

    /// One sentence for a failure of git or the disk.
    static func message(of error: any Error) -> String {
        switch error {
        case GitError.commandFailed(let command, let status, let message, _):
            message.isEmpty ? "git \(command) failed with exit status \(status)." : message
        case GitError.timedOut(let command): "git \(command) took too long and was stopped."
        default: String(describing: error)
        }
    }
}
