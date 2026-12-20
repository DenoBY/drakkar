import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectWorktrees {
    // MARK: - Counts

    /// Reads the line counts of every copy: workspaces since their fork from the main branch (child
    /// workspaces from their parent's branch), agents' copies against their parent's branch, external
    /// worktrees against the main branch.
    ///
    /// One `git diff --numstat` per copy; agents' copies also get what they hold read again
    /// (``refreshWork(of:refs:)``), what keeps them busy only by ``refreshBusy(workRead:)``.
    ///
    /// - Returns: The agents' copies whose work it read.
    @discardableResult
    func refreshCounts() async -> Set<ObjectIdentifier> {
        await refreshCounts(of: model.copies.filter { $0.availability == .present })
    }

    /// Reads the line counts of `copies`, a few at once, with the refs listed once for all of them.
    ///
    /// - Returns: The agents' copies whose work it read.
    @discardableResult
    func refreshCounts(of copies: [WorkspaceModel]) async -> Set<ObjectIdentifier> {
        let agents = Set(model.agentWorktrees.values.joined().map(ObjectIdentifier.init))
        let refs = copies.contains { agents.contains(ObjectIdentifier($0)) } ? await agentCopies.readRefs() : nil
        return await forEachCopy(copies) { copy in await self.refreshCounts(of: copy, refs: refs) }
    }

    /// Reads the line counts of one copy against what it is measured by; a missing copy is skipped.
    ///
    /// - Parameters:
    ///   - copy: The copy.
    ///   - refs: The refs listed for the pass; `nil` lists them for this copy alone.
    /// - Returns: True when it read the work of an agent's copy.
    @discardableResult
    func refreshCounts(of copy: WorkspaceModel, refs: CopyRefs? = nil) async -> Bool {
        guard copy.availability == .present else { return false }
        var readWork = false
        if model.workspaces.contains(where: { $0 === copy }) {
            guard await updateCounts(of: copy, base: defaultBase(of: copy)) else { return false }
            await delegate?.forgetMergeIfMoved(copy)
        } else if let parentPath = model.agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key {
            await updateCounts(of: copy, base: countBase(of: parentPath))
            let shared: CopyRefs
            if let refs { shared = refs } else { shared = await agentCopies.readRefs() }
            let commits = await refreshWork(of: copy, refs: shared)
            readWork = true
            if let commits { agentCopies.scheduleRemovalCheck(of: copy, at: commits) }
        } else if model.externalWorktrees.contains(where: { $0 === copy }) {
            await updateCounts(of: copy, base: model.main.branch ?? "HEAD")
        }
        delegate?.scheduleMergeChecks(after: [copy])
        agentCopies.scheduleAgentFileChecks(after: [copy])
        return readWork
    }

    /// The branch a copy is measured against by default: the branch a workspace merges into
    /// (``ProjectStore/mergeTarget(of:)``) when it is not the main checkout's, else the main checkout's.
    package func defaultBase(of copy: WorkspaceModel) -> String {
        if copy.isWorkspace, let target = delegate?.mergeTarget(of: copy), !target.isMainCheckout {
            return target.branch
        }
        return model.main.branch ?? "HEAD"
    }

    /// Returns false when the counts could not be read or the copy left the lists meanwhile.
    @discardableResult
    private func updateCounts(of copy: WorkspaceModel, base: String) async -> Bool {
        let stats: [DiffStat]
        do {
            stats = try await services.git.numstat(.sinceMergeBase(base: base), paths: [], in: copy.path)
        } catch {
            // One broken worktree must not hide the counts of the others.
            Self.log.error("Worktree counts failed", error: error)
            return false
        }
        // Re-check after await: the copy may have been removed meanwhile.
        guard model.copies.contains(where: { $0 === copy }) else { return false }
        copy.update(additions: stats.additionsTotal, deletions: stats.deletionsTotal, files: stats.count)
        if copy.isWorkspace {
            // A failed count leaves the buttons offered: git then explains itself when they run.
            let ahead = try? await services.git.commitCount("\(base)..HEAD", in: copy.path)
            // New files are not in the line counts, yet they are what "Commit first" asks for; Drakkar's
            // tools report these files too.
            let inside = watch.nested(in: copy.path)
            let read = try? await services.git.status(in: copy.path)
            let status = read?.excluding(nested: inside)
            let operation = await stoppedOperation(in: copy, status: read)
            // Re-check after await: the copy may have been removed meanwhile.
            guard model.copies.contains(where: { $0 === copy }) else { return false }
            copy.update(commitsAhead: ahead)
            copy.update(uncommitted: status?.changes.count)
            copy.update(operation: operation)
            if let ahead, let head = status?.head, base == delegate?.mergeTarget(of: copy).branch {
                noteMergeOutside(copy, ahead: ahead, head: head, target: base)
            } else {
                copy.noteAhead(at: nil)
            }
        }
        return true
    }

    /// The merge or rebase stopped in the workspace `copy`, read with its `status`; the one known before
    /// when it cannot be read.
    private func stoppedOperation(in copy: WorkspaceModel, status: StatusSnapshot?) async -> GitOperation? {
        guard let status else { return copy.stoppedOperation }
        do {
            return try await services.git.operationInProgress(in: copy.path, status: status)
        } catch {
            Self.log.error("Reading a workspace's stop failed", error: error)
            return copy.stoppedOperation
        }
    }

    /// Marks `copy` merged when `target`, the branch it merges into, took the commit it was ahead at.
    ///
    /// That is a merge from a terminal or by its agent. A branch reset back to its target moved its
    /// head, so it says "No commits yet" instead.
    private func noteMergeOutside(_ copy: WorkspaceModel, ahead: Int, head: String, target: String) {
        if ahead > 0 {
            copy.noteAhead(at: (head, target))
            return
        }
        // Drakkar's own Merge holds it: that merge tells the backlog, with the commit it made in the target.
        guard !removals.finishingByUser.contains(PathKey.normalized(copy.path)) else { return }
        if let seen = copy.aheadTip, seen == (head, target), !copy.isMerged {
            copy.markMerged(tip: head)
            delegate?.noteMergedInBacklog(copy, commit: copy.mergeCommit, wholeGroup: false)
        }
        copy.noteAhead(at: nil)
    }

    /// The branch a copy is compared with when it has a parent: the parent's branch, or the commit it
    /// is on when detached.
    func countBase(of parentPath: URL) -> String {
        if let branch = delegate?.workspace(at: parentPath)?.branch { return branch }
        return watch.entry(at: parentPath)?.worktree.head ?? "HEAD"
    }

    // MARK: - Busy

    /// Checks what keeps each agent's copy and external worktree busy and reads the work they hold.
    ///
    /// The sidebar calls it when it opens a `⑂ agent worktrees` row or the EXTERNAL group, and before
    /// Delete. It walks every process of the user, so it does not run with each refresh; a copy a process
    /// keeps busy is checked again by itself once that process exits (``AgentCopies/watchBusyProcesses()``).
    ///
    /// - Parameter workRead: Copies whose work the caller has just read, by identity: only what keeps
    ///   them busy is checked.
    package func refreshBusy(workRead: Set<ObjectIdentifier> = []) async {
        await refreshBusy(of: model.watchedCopies, workRead: workRead)
        agentCopies.watchBusyProcesses()
    }

    /// Checks what keeps `checked` busy and reads the work they hold, but for the copies in `workRead`.
    func refreshBusy(of checked: [WorkspaceModel], workRead: Set<ObjectIdentifier>) async {
        let entries = checked.compactMap { watch.entry(at: $0.path) }
        guard !entries.isEmpty else { return }
        let found = await services.occupancy.busyReasons(of: entries)
        let reasons = Dictionary(found.map { (PathKey.normalized($0.key), $0.value) }, uniquingKeysWith: +)
        let unread = checked.filter { !workRead.contains(ObjectIdentifier($0)) }
        var works: [ObjectIdentifier: (work: CopyWork, commits: CopyCommits?)] = [:]
        var refsRead = 0
        if !unread.isEmpty {
            let refs = await agentCopies.readRefs()
            refsRead = refs.number
            for copy in unread {
                // A failed read leaves the state to the line counts alone.
                works[ObjectIdentifier(copy)] = await readWork(of: copy, refs: refs) ?? (CopyWork(), nil)
            }
        }
        for copy in checked {
            // Re-check after await: the copy may have been removed meanwhile.
            guard model.copies.contains(where: { $0 === copy }) else { continue }
            var busy = reasons[PathKey.normalized(copy.path)] ?? []
            if !model.tabs(for: copy).isEmpty { busy.append(.drakkarTab) }
            guard let (work, commits) = works[ObjectIdentifier(copy)], refsRead >= copy.workRefsRead else {
                copy.update(busy: busy)
                continue
            }
            copy.workRefsRead = refsRead
            copy.update(busy: busy, uncommitted: work.uncommitted, uniqueCommits: work.uniqueCommits)
            if copy.copyState != nil { copy.update(agentWork: work) }
            // This read may have overtaken a refresh's, which then sent nothing to the removal check.
            if let commits { agentCopies.scheduleRemovalCheck(of: copy, at: commits) }
        }
    }

    /// Reads again what an agent's copy holds that its parent lacks, without what keeps it busy.
    ///
    /// Its parent's branch moving takes its commits in or leaves them out, whoever moved it: Merge,
    /// an agent, or git in a terminal. Its row's state follows.
    ///
    /// A failed read keeps what the last one found: it comes with every refresh. So does work read with
    /// refs listed before those of the work shown: overlapping refreshes may end in any order.
    ///
    /// - Returns: The commits of the copy and of its parent's branch the work was read at; `nil` when it
    ///   kept what it had.
    private func refreshWork(of copy: WorkspaceModel, refs: CopyRefs) async -> CopyCommits? {
        let read = await readWork(of: copy, refs: refs)
        // Re-check after await: the copy may have been removed meanwhile.
        guard let read, model.copies.contains(where: { $0 === copy }), refs.number >= copy.workRefsRead else {
            return nil
        }
        copy.workRefsRead = refs.number
        copy.update(uncommitted: read.work.uncommitted)
        copy.update(uniqueCommits: read.work.uniqueCommits)
        copy.update(agentWork: read.work)
        return read.commits
    }

    /// Reads the uncommitted files, nested worktrees left out, the unique commits of a copy and, for an
    /// agent's copy, the commits its parent's branch lacks: Clean up keeps those even when another
    /// branch, such as a pushed one, holds them, unless the parent's branch has their changes.
    ///
    /// An agent's copy also gets its agent-file edits not carried into its parent. `nil` when git could
    /// not read it.
    ///
    /// The working tree is read every time: an edit changes neither a commit nor the index. The commit
    /// counts depend on commits alone, so they are kept by the copy's commit, its parent's and the
    /// refs (``AgentCopies/hold(of:in:)``, ``AgentCopies/uniqueCommits(of:in:refs:)``) and git is asked only
    /// once one moved.
    ///
    /// - Returns: The work, and the commits of the copy and of its parent's branch it was measured at:
    ///   `nil` outside an agent's copy or for one without a commit.
    private func readWork(of copy: WorkspaceModel, refs: CopyRefs) async -> (work: CopyWork, commits: CopyCommits?)? {
        let git = services.git
        var uncommitted: Int?
        var unique: Int?
        var ahead: Int?
        var changesInParent = false
        var agentFileEdits = AgentFileEdits.none
        var commits: CopyCommits?
        do {
            let inside = watch.nested(in: copy.path)
            let status = try await git.status(in: copy.path).excluding(nested: inside)
            uncommitted = status.changes.count
            if let branch = copy.branch {
                unique = try await agentCopies.uniqueCommits(of: branch, in: copy.path, refs: refs)
            }
            if let parentPath = model.agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key,
                let head = status.head
            {
                // By commit when the refs name the parent's: the answer is kept for the two commits.
                let base = countBase(of: parentPath)
                let parentTip = refs.commit(of: base) ?? base
                commits = CopyCommits(head: head, parentTip: parentTip)
                let hold = try await agentCopies.hold(of: head, in: parentTip)
                ahead = hold.missing
                changesInParent = hold.missing > 0 && hold.holdsAll
                agentFileEdits = await agentCopies.uncarriedAgentFiles(of: copy)
            }
        } catch {
            Self.log.error("Reading a copy's work failed", error: error)
            return nil
        }
        let work = CopyWork(
            uncommitted: uncommitted,
            uniqueCommits: unique,
            commitsAhead: ahead,
            changesInParent: changesInParent,
            agentFileEdits: agentFileEdits
        )
        return (work, commits)
    }

    /// Runs `read` for each of `copies`, ``copyReadWidth`` at once: each read waits mostly on git.
    ///
    /// - Returns: The copies `read` returned true for.
    func forEachCopy(
        _ copies: [WorkspaceModel],
        _ read: @escaping @MainActor (WorkspaceModel) async -> Bool
    ) async -> Set<ObjectIdentifier> {
        await withTaskGroup(of: (ObjectIdentifier, Bool).self) { group in
            var pending = copies.makeIterator()
            func start(_ copy: WorkspaceModel) {
                group.addTask { (ObjectIdentifier(copy), await read(copy)) }
            }
            for _ in 0..<Self.copyReadWidth {
                guard let copy = pending.next() else { break }
                start(copy)
            }
            var chosen: Set<ObjectIdentifier> = []
            while let (copy, picked) = await group.next() {
                if picked { chosen.insert(copy) }
                guard !Task.isCancelled else { continue }
                if let next = pending.next() { start(next) }
            }
            return chosen
        }
    }
}
