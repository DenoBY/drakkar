import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The merge itself: the asker's checks, the checks right before git, the synced files' choices, git, then what
// follows a merge that went in. Each check reads the disk again: the agent may have committed, the target may be on
// another branch.
extension WorkspaceMerger {
    /// What a merge did, before the Delete after it.
    struct Ran: Sendable {
        var done: MergeDone
        /// The Delete after the merge, run once the merge let the workspace go; `nil` when none was asked for or the
        /// merge did not go in.
        var deleteAfter: AfterMerge?
        /// The tip of the branch the merge took, which the Delete after it counts as merged.
        var mergedTip: String?
    }

    /// Runs the merge `params` asks for once the workspace is claimed for it.
    ///
    /// - Parameters:
    ///   - params: The merge.
    ///   - agents: What the engine knows of its agents.
    ///   - isStopped: True once the asker stopped it; read at each check up to right before git.
    /// - Returns: What the merge did, with the Delete after it to run.
    func run(
        _ params: MergeParams,
        agents: Agents,
        isStopped: @escaping @Sendable () -> Bool = { false }
    ) async -> Ran {
        let request = params.request
        let name = request.told.name
        let stopped = { (stop: MergeStop) in Ran(done: MergeDone(outcome: .stopped(stop))) }
        let refuse = { (reason: String) in stopped(MergeStop(reason: reason)) }
        if isStopped() { return stopped(Self.stoppedByAsker) }
        if !request.byUser, let stop = await stoppedInWorkspace(request) { return stopped(stop) }
        let read: Read
        do {
            guard let found = try await self.read(request) else { return refuse("\(name) has no branch checked out.") }
            read = found
        } catch {
            return stopped(Self.stop(error))
        }
        let facts = read.facts
        if let confirmed = params.confirmed {
            guard confirmed.key == facts.key else {
                let reason = Self.changedMeanwhile("\(confirmed.target) or \(name)", byUser: true)
                return stopped(MergeStop(reason: reason, closesDialog: true))
            }
        } else if let reason = await agentRefusal(of: read, request: request) {
            return Ran(done: MergeDone(outcome: .stopped(MergeStop(reason: reason)), facts: facts))
        }
        if !request.byUser, params.way != .mergeCommit {
            // Squash and rebase rewrite what the branch's commits become: the user picks them in the Merge dialog.
            return refuse("Only the user squashes or rebases, in Review's Merge dialog.")
        }
        if !request.byUser, facts.commits.isEmpty {
            return await carryMerged(read, params: params)
        }
        let shownTarget = params.confirmed?.target ?? facts.into.branch
        let checks = Checks(
            merger: self,
            read: read,
            params: params,
            shownTarget: shownTarget,
            agents: agents,
            isStopped: isStopped
        )
        var ran = await mergeChecked(checks)
        ran.done.facts = facts
        return ran
    }

    /// Why an agent's merge does not run: a merge or rebase stopped in the workspace.
    ///
    /// Read before its uncommitted files: asked to commit them, the agent would commit the user's unfinished merge, and
    /// a rebase stopped there has no branch checked out.
    private func stoppedInWorkspace(_ request: MergeRequest) async -> MergeStop? {
        do {
            guard let stop = try await git.operationInProgress(in: request.workspace, status: nil) else { return nil }
            return MergeStop(reason: Self.stoppedRefusal(of: request.told.name, stop))
        } catch {
            return Self.stop(error)
        }
    }

    /// How a merge its asker stopped ends: nothing merged, nothing told.
    static let stoppedByAsker = MergeStop(
        reason: "Its asker stopped it before git.",
        rightBeforeGit: true,
        byAsker: true
    )

    /// Returns why an agent's merge does not run: a parent on a detached HEAD, uncommitted changes of the workspace's
    /// own, a refusal of the dialog, conflict markers left in its synced files, no commits of its own; `nil` when it
    /// runs.
    private func agentRefusal(of read: Read, request: MergeRequest) async -> String? {
        let facts = read.facts
        let name = request.told.name
        if !facts.into.isParent, read.listsParent {
            // Not named: on a detached HEAD its name is its ws-N folder, which agents are never shown.
            return "\(name)'s parent workspace has no branch checked out, so the merge would go into "
                + "\(facts.into.name) instead. Try again once the parent is back on its branch."
        }
        let uncommitted: [String]
        do {
            uncommitted = try await git.status(in: request.workspace).excluding(nested: read.nested).changes
                .map(\.path).sorted()
        } catch {
            return Self.failure(error).reason
        }
        if let refusal = facts.refusal { return refusal.reason }
        if !uncommitted.isEmpty {
            return "\(name) has uncommitted changes: " + uncommitted.joined(separator: ", ") + ". Commit them first."
        }
        if let base = read.destination.agentFilesBase {
            let marked = await markedAgentFiles(of: request.workspace, base: base)
            if !marked.isEmpty {
                return "Conflict markers are still in " + marked.joined(separator: ", ")
                    + ". Settle them, then merge again."
            }
        }
        // A workspace merged already only carries its agent files.
        guard facts.commits.isEmpty, request.told.mergedTip == nil else { return nil }
        return "\(name) has no commits to merge."
    }

    /// The synced files Drakkar wrote conflict markers into in `workspace` that still hold a whole conflict with the
    /// join's labels, which a carry into the base leaves open.
    private func markedAgentFiles(of workspace: URL, base: AgentFilesBase) async -> [String] {
        guard let record = await agentFiles.record(of: workspace) else { return [] }
        // The labels the join writes, which the carry looks for too.
        let (ours, theirs) = (workspace.lastPathComponent, base.folder.lastPathComponent)
        var marked: [String] = []
        for path in record.marked {
            guard let data = await agentFiles.versions(of: path, copy: workspace)?.copy,
                ConflictMarkers.wholeConflict(in: data, ours: ours, theirs: theirs)
            else { continue }
            marked.append(path)
        }
        return marked
    }

    /// Checks right before git, writes the synced files' choices, merges and finishes a merge that went in.
    private func mergeChecked(_ checks: Checks) async -> Ran {
        let (read, params) = (checks.read, checks.params)
        let request = params.request
        let pending = Set(params.synced.map(\.path))
        if let stopped = await checks.beforeGit(pending: pending) { return Ran(done: MergeDone(outcome: stopped)) }
        // The last moment the asker's stop is taken: from here on the merge goes on, its synced choices first.
        if checks.isStopped() { return Ran(done: MergeDone(outcome: .stopped(Self.stoppedByAsker))) }
        if !params.synced.isEmpty {
            let unwritten = { (error: AgentFilesError) in
                Ran(done: MergeDone(outcome: .stopped(MergeStop(reason: ErrorText.of(error), rightBeforeGit: true))))
            }
            guard let base = read.destination.agentFilesBase else { return unwritten(.notSynced) }
            do throws(AgentFilesError) {
                let changed = try await agentFiles.resolveForMerge(params.synced, copy: request.workspace, base: base)
                guard changed.isEmpty else { return Ran(done: MergeDone(outcome: .syncedChanged(changed))) }
            } catch {
                return unwritten(error)
            }
        }
        let outcome: MergeOutcome
        do {
            outcome = try await checks.runGit()
        } catch {
            return Ran(done: MergeDone(outcome: .failed(Self.failure(error))))
        }
        switch outcome {
        case .conflicted(let paths, let withUncommitted):
            let files = await conflictFiles(
                paths,
                branch: read.facts.branch,
                into: read.facts.into.revision,
                counted: !withUncommitted,
                in: read.facts.into.folder
            )
            let ended = MergeEnded.conflicted(
                files: files,
                withUncommittedChanges: withUncommitted,
                markers: MarkedAgentFiles(),
                syncedWritten: !params.synced.isEmpty
            )
            return Ran(done: MergeDone(outcome: ended))
        case .merged(_, let uncommitted):
            return await finish(read, params: params, uncommitted: uncommitted)
        }
    }

    /// Reads what a merge that went in left, carries the synced files and readies the Delete after it.
    private func finish(_ read: Read, params: MergeParams, uncommitted: UncommittedRestore) async -> Ran {
        let request = params.request
        let facts = read.facts
        let into = facts.into
        // A rebase gives the branch new commits; the other ways merged the tip the facts read.
        var tip = facts.tip
        var commit: String?
        do {
            if params.way == .rebase { tip = try await git.status(in: request.workspace).head }
            commit =
                into.checkout == .inFolder
                ? try await git.status(in: into.folder).head
                : try await git.revision(into.revision, in: into.folder)
        } catch {
            // The merge went in: the window marks it merged at the tip it knows, or not at all.
            if params.way == .rebase { tip = nil }
            deleter.log.error("Reading the merged tip failed", detail: String(describing: error))
        }
        var went = MergeWent(tip: tip, commit: commit)
        if case .keptInStash(let stash) = uncommitted { went.stash = stash }
        if let base = read.destination.agentFilesBase,
            case .carried(let carry) = await agentFiles.check(request.workspace, base: base, mergedTip: tip)
        {
            went.carried = CarriedAgentFiles(carry: carry, base: base.folder)
        }
        var ran = Ran(done: MergeDone(outcome: .merged(went)), mergedTip: tip)
        if params.deleteAfter {
            ran.deleteAfter = AfterMerge(
                target: into.branch,
                squashed: params.way == .squash,
                tip: facts.tip,
                commits: facts.commits.count,
                agreed: params.confirmed?.agreed ?? [],
                byUser: request.byUser
            )
        } else if !request.byUser {
            went.markers = await markOpenConflicts(of: request.workspace, read: read, carried: went.carried)
            ran.done.outcome = .merged(went)
        }
        return ran
    }

    /// For an agent's merge of a workspace merged already: carries its synced files not in the target yet, then readies
    /// the Delete after it when asked and nothing is left open.
    private func carryMerged(_ read: Read, params: MergeParams) async -> Ran {
        let request = params.request
        let workspace = request.workspace
        let facts = read.facts
        var went = MergeWent(tip: facts.tip, commit: nil)
        var notCarried = false
        if let base = read.destination.agentFilesBase, await agentFiles.record(of: workspace) != nil {
            var conflicts: [AgentFileConflict] = []
            var elsewhere = false
            switch await agentFiles.check(workspace, base: base, mergedTip: request.told.mergedTip) {
            case .elsewhere: elsewhere = true
            case .unchanged(let open): conflicts = open
            case .carried(let carry):
                went.carried = CarriedAgentFiles(carry: carry, base: base.folder)
                conflicts = carry.conflicts
            case .notSynced, .unreadRecord, .failed: break
            }
            // Files made from another base go nowhere: Review does not carry them either.
            let keeps = await AgentFileEdits.uncarried(at: workspace, in: agentFiles).keepsCopy
            if !elsewhere, keeps || !conflicts.isEmpty {
                do throws(AgentFilesError) {
                    let carry = try await agentFiles.carry(.toBase, copy: workspace, base: base)
                    went.carried = CarriedAgentFiles(
                        carry: went.carried.map { $0.carry.followed(by: carry) } ?? carry,
                        base: base.folder
                    )
                } catch {
                    return Ran(done: MergeDone(outcome: .notCarried(ErrorText.of(error)), facts: facts))
                }
            }
            notCarried = went.carried?.carry.conflicts.contains { $0.direction == .toBase } ?? false
        }
        var ran = Ran(done: MergeDone(outcome: .alreadyMerged(went), facts: facts), mergedTip: request.told.mergedTip)
        if params.deleteAfter, !notCarried {
            ran.deleteAfter = AfterMerge(
                target: facts.into.branch,
                squashed: false,
                tip: facts.tip,
                commits: 0,
                agreed: [],
                byUser: false
            )
        } else {
            went.markers = await markOpenConflicts(of: workspace, read: read, carried: went.carried)
            ran.done.outcome = .alreadyMerged(went)
        }
        return ran
    }

    /// Gives the synced files a carry into the target left open, which both sides changed in the same lines, the
    /// target's lines between conflict markers, for the asking agent to settle.
    ///
    /// - Parameters:
    ///   - workspace: The merged workspace.
    ///   - read: What the merge read.
    ///   - carried: What the carry did; `nil` reads the conflicts still open.
    /// - Returns: The files that got the markers.
    func markOpenConflicts(of workspace: URL, read: Read, carried: CarriedAgentFiles? = nil) async
        -> MarkedAgentFiles
    {
        guard let base = read.destination.agentFilesBase else { return MarkedAgentFiles() }
        let open: [AgentFileConflict]
        if let carried {
            open = carried.carry.conflicts
        } else {
            switch await agentFiles.check(workspace, base: base, mergedTip: nil) {
            case .elsewhere(let conflicts), .unchanged(let conflicts): open = conflicts
            case .carried(let carry): open = carry.conflicts
            case .notSynced, .unreadRecord, .failed: open = []
            }
        }
        let both = open.filter { $0.direction == .toBase && $0.reason == .bothChanged }.map(\.path)
        return await join(both, into: workspace, base: base)
    }

    /// Brings the target's lines of the text files among `paths` into the workspace between conflict markers, as
    /// Update project does.
    func join(_ paths: [String], into workspace: URL, base: AgentFilesBase) async -> MarkedAgentFiles {
        var joinable: [String] = []
        for path in paths {
            guard let versions = await agentFiles.versions(of: path, copy: workspace),
                let mine = versions.copy, let theirs = versions.base,
                AgentFileVersions.text(of: mine) != nil, AgentFileVersions.text(of: theirs) != nil
            else { continue }
            joinable.append(path)
        }
        guard !joinable.isEmpty else { return MarkedAgentFiles() }
        do throws(AgentFilesError) {
            let carry = try await agentFiles.joinIntoCopy(joinable, copy: workspace, base: base)
            let left = Set(carry.conflicts.map(\.path))
            return MarkedAgentFiles(paths: joinable.filter { !left.contains($0) })
        } catch {
            return MarkedAgentFiles(failure: ErrorText.of(error))
        }
    }

    /// Conflicting files with the number of conflicts in each, read from git's trial merge into `target`: the branch
    /// checked out in `folder`, or a branch checked out nowhere.
    func conflictFiles(_ paths: [String], branch: String, into target: String, counted: Bool, in folder: URL) async
        -> [ConflictFile]
    {
        let uncounted = paths.map { ConflictFile(path: $0, conflicts: nil) }
        guard counted else { return uncounted }
        do {
            let check = try await git.checkMerge(branch, into: target, in: folder)
            guard let tree = check.tree else { return uncounted }
            var files: [ConflictFile] = []
            for path in paths {
                let data = try await git.fileContents(path, at: .ref(tree), in: folder)
                let count = data.flatMap { String(validating: $0, as: UTF8.self) }.map(ChildMergeMessage.conflictCount)
                files.append(ConflictFile(path: path, conflicts: count.flatMap { $0 > 0 ? $0 : nil }))
            }
            return files
        } catch {
            deleter.log.error("Counting conflicts failed", detail: String(describing: error))
            return uncounted
        }
    }
}
