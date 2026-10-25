import DrakkarCore
import DrakkarServices
import Foundation

/// An agent's copy Clean up leaves, with why.
package struct StayingCopy: Hashable {
    /// Why the copy stays.
    package enum Reason: Hashable {
        /// An agent, a process or a Drakkar tab works there.
        case inUse
        /// A live Claude process or another tool keeps it locked: `locked by claude (pid 412)`,
        /// `locked: <its reason>`. A lock whose Claude process is gone does not keep it.
        case locked(String)
        /// It holds what its parent lacks: lines, uncommitted files, commits or agent-file edits not
        /// carried there.
        case work(additions: Int, deletions: Int, uncommitted: Int, commits: Int, agentFiles: AgentFileEdits)
    }

    package var name: String
    package var reason: Reason
}

/// What Clean up removes under one `⑂ N agent worktrees` row and what it leaves, read right before
/// the confirmation.
package struct CopyCleanupPlan {
    /// A clean copy as the confirmation saw it.
    package struct Going {
        package let copy: WorkspaceModel
        /// The commit it was on: a copy that moved since keeps its place.
        let head: String
    }

    /// The copy the agents' copies were made from: the main checkout or a workspace.
    package let parentPath: URL
    /// The branch that holds every commit of the copies that go: the parent's.
    package let parentBranch: String
    package let going: [Going]
    package let staying: [StayingCopy]
}

/// What a fresh read says about one copy for Clean up.
private enum CleanupVerdict {
    /// Nothing to lose: its commits are in the parent's branch, or at least their changes are.
    case clean(head: String)
    case inUse
    case locked(String)
    case work(commits: Int)
}

/// What became of one copy Clean up was to remove.
private enum CleanupOutcome {
    case removed
    /// It changed, got busy or left the row since the confirmation.
    case changed
    /// Git or the trash refused; the reason as it said.
    case failed(String)
}

extension ProjectStore {
    // MARK: - Clean up

    /// The copies of the row under `parentPath` that hold nothing their parent lacks and that nothing
    /// uses, as the last check of the group saw them; `nil` before any was checked (``refreshBusy(workRead:)``,
    /// which a refresh runs for copies it lists first).
    ///
    /// Clean up reads them again before it asks and before each goes.
    ///
    /// - Parameters:
    ///   - parentPath: The copy the agents' copies were made from.
    ///   - tab: The tab whose row it is (``agentWorktrees(under:tab:)``); `nil` for the parent's own row.
    /// - Returns: How many of the row's copies Clean up would remove, `nil` before any was checked.
    package func cleanCopyCount(under parentPath: URL, tab: UUID? = nil) -> Int? {
        let copies = agentWorktrees(under: parentPath, tab: tab).filter { $0.availability == .present }
        guard copies.contains(where: { $0.busyReasons != nil }) else { return nil }
        return copies.filter(looksClean).count
    }

    /// True when the last check found `copy` clean and unused: no uncommitted files or agent-file edits
    /// not carried, no commits or lines its parent lacks (commits whose changes the parent has, squashed
    /// or cherry-picked, count as its own), no process, live lock, tab or running subagent there.
    ///
    /// A copy whose commits only another branch holds, such as a pushed one, is not clean: Clean up
    /// would keep it.
    private func looksClean(_ copy: WorkspaceModel) -> Bool {
        guard copy.busyReasons != nil, copy.uncommittedCount == 0, copy.commitsAhead == 0 || copy.changesInParent,
            !copy.isBusy, tabs(for: copy).isEmpty
        else { return false }
        let state = copyState(of: copy)
        return state == .clean || state == .merged
    }

    /// Reads every copy of the row under `parentPath` afresh and splits them into those Clean up removes
    /// and those it leaves; `nil` when the row has no copies.
    ///
    /// A copy goes only when it has no uncommitted files or agent-file edits not carried, every commit it
    /// is on is in the parent's branch or merging it there would change no file (``hold(of:in:)``),
    /// nothing works there (a process, a Claude lock, a Drakkar tab, a subagent or workflow agent its
    /// `claude` still runs) and no worktree is nested in it. It works the same for copies without
    /// Drakkar's marker, such as `wf_…` ones of older Claude Code workflows: git decides.
    /// Without a clean copy it says so in a notice: the confirmation would have nothing to ask.
    ///
    /// - Parameters:
    ///   - parentPath: The copy the agents' copies were made from.
    ///   - tab: The tab whose row it is (``agentWorktrees(under:tab:)``); `nil` for the parent's own row.
    /// - Returns: The copies that go and those that stay, `nil` when the row has none.
    package func planCleanup(under parentPath: URL, tab: UUID? = nil) async -> CopyCleanupPlan? {
        guard !agentWorktrees(under: parentPath, tab: tab).isEmpty else { return nil }
        let parentBranch = countBase(of: parentPath)
        await refreshBusy()
        var going: [CopyCleanupPlan.Going] = []
        var staying: [StayingCopy] = []
        // Re-read after await: the refresh may have listed or dropped copies.
        for copy in agentWorktrees(under: parentPath, tab: tab) where copy.availability == .present {
            switch await verdict(on: copy, parentBranch: parentBranch) {
            case .clean(let head):
                going.append(CopyCleanupPlan.Going(copy: copy, head: head))
            case .inUse:
                staying.append(StayingCopy(name: copy.folderName, reason: .inUse))
            case .locked(let note):
                staying.append(StayingCopy(name: copy.folderName, reason: .locked(note)))
            case .work(let commits):
                let reason = StayingCopy.Reason.work(
                    additions: copy.additions,
                    deletions: copy.deletions,
                    uncommitted: copy.uncommittedCount ?? 0,
                    commits: max(commits, copy.uniqueCommits ?? 0, copy.commitsAhead ?? 0),
                    agentFiles: copy.agentFileEdits
                )
                staying.append(StayingCopy(name: copy.folderName, reason: reason))
            }
        }
        if going.isEmpty {
            let detail = Self.whyStaying(staying, parentBranch: parentBranch)
            notice = .done(title: "No clean agent worktrees", detail: detail)
        }
        return CopyCleanupPlan(parentPath: parentPath, parentBranch: parentBranch, going: going, staying: staying)
    }

    /// `editor-fixes-test: 21 commits not in main; agent-a1: locked by claude (pid 412).` for the copies
    /// that stay, the first three named.
    static func whyStaying(_ staying: [StayingCopy], parentBranch: String) -> String {
        guard !staying.isEmpty else { return "Each one holds work or is in use." }
        let shown = 3
        var parts = staying.prefix(shown).map { "\($0.name): \(why($0.reason, parentBranch: parentBranch))" }
        if staying.count > shown { parts.append("\(staying.count - shown) more") }
        return parts.joined(separator: "; ") + "."
    }

    private static func why(_ reason: StayingCopy.Reason, parentBranch: String) -> String {
        func plural(_ count: Int, _ one: String, _ many: String) -> String {
            count == 1 ? "1 \(one)" : "\(count) \(many)"
        }
        switch reason {
        case .inUse:
            return "in use"
        case .locked(let note):
            return note
        case .work(let additions, let deletions, let uncommitted, let commits, let agentFiles):
            // The code first, as without agent files; after it the base goes without saying.
            let andFiles: String
            let alone: String?
            switch agentFiles.count {
            case nil:
                andFiles = "; its synced files could not be read"
                alone = "its synced files could not be read"
            case 0?:
                andFiles = ""
                alone = nil
            case let count?:
                let files = plural(count, "synced file", "synced files")
                andFiles = " and \(files) not carried"
                alone = "\(files) not carried to \(parentBranch)"
            }
            if uncommitted > 0 { return plural(uncommitted, "uncommitted file", "uncommitted files") + andFiles }
            if commits > 0 { return plural(commits, "commit", "commits") + " not in \(parentBranch)" + andFiles }
            if let alone, additions == 0, deletions == 0 { return alone }
            return "+\(additions) −\(deletions) not in \(parentBranch)" + andFiles
        }
    }

    /// What a live lock on `copy` says, from the last check; `nil` when no live lock holds it.
    ///
    /// A Claude lock whose process is gone is left out: removal clears it.
    private func lockNote(of copy: WorkspaceModel) -> String? {
        for reason in copy.busyReasons ?? [] {
            switch reason {
            case .claudeLock(alive: true):
                if case .claude(_, _, let pid, _) = copy.lock { return "locked by claude (pid \(pid))" }
                return "locked by claude"
            case .foreignLock(let text):
                return text.isEmpty ? "locked" : "locked: \(text)"
            case .process, .drakkarTab, .claudeLock(alive: false), .setup, .leftBehind:
                continue
            }
        }
        return nil
    }

    /// Reads whether `copy` is clean against `parentBranch` and free.
    private func verdict(on copy: WorkspaceModel, parentBranch: String) async -> CleanupVerdict {
        if let note = lockNote(of: copy) { return .locked(note) }
        if subagentMarker(of: copy).map(isOtherDrakkars) == true { return .locked("another Drakkar's") }
        if isInUse(copy) { return .inUse }
        guard looksClean(copy) else { return .work(commits: 0) }
        let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
        guard inside.isEmpty else { return .work(commits: 0) }
        do {
            let status = try await services.git.status(in: copy.path)
            guard status.changes.isEmpty, let head = status.head else { return .work(commits: 0) }
            let hold = try await hold(of: head, in: parentBranch)
            // Re-check after await: a tab may have opened there meanwhile.
            if isInUse(copy) { return .inUse }
            return hold.holdsAll ? .clean(head: head) : .work(commits: hold.missing)
        } catch {
            Self.log.error("Reading a copy for Clean up failed: \(String(describing: error), privacy: .private)")
            return .work(commits: 0)
        }
    }

    /// True when something may still work in `copy`: what the last check found there, a Drakkar tab,
    /// or a subagent or workflow agent that works there (``runsAgent(_:)``), as its row says `working`.
    private func isInUse(_ copy: WorkspaceModel) -> Bool {
        copy.isBusy || copyState(of: copy) == .working || !tabs(for: copy).isEmpty
    }

    /// Moves the clean copies of `plan` to the trash under one batch, so one Undo brings them all back
    /// for 2 minutes; a copy that changed since the confirmation stays.
    ///
    /// Each copy is read again right before it goes (GIT-4). Its branch is deleted at the purge with
    /// `-d`, which keeps any commit no other branch holds; a branch whose changes only are in the
    /// parent's goes with `-D`, and only while it is at the same tip and the parent's branch still
    /// holds it. A copy git or the trash refused is named in the notice with the reason.
    package func runCleanup(_ plan: CopyCleanupPlan) async {
        guard let app, !plan.going.isEmpty, !isCleaningCopies else { return }
        isCleaningCopies = true
        defer { isCleaningCopies = false }
        let batch = UUID()
        var removed = 0
        var changed: [String] = []
        var failed: [String] = []
        for going in plan.going {
            switch await trashIfStillClean(going, plan: plan, batch: batch, app: app) {
            case .removed:
                removed += 1
            case .changed:
                changed.append(going.copy.folderName)
            case .failed(let reason):
                failed.append("\(going.copy.folderName) not deleted: \(reason)")
            }
        }
        if removed > 0 { noteWorkspaceRemoved() }
        await refreshGit()
        var details = failed
        if !changed.isEmpty { details.append("Changed since, so they stay: " + changed.joined(separator: ", ") + ".") }
        let detail = details.isEmpty ? nil : details.joined(separator: " ")
        guard removed > 0 else {
            notice = .failure(title: "No agent worktrees deleted", detail: detail ?? "")
            return
        }
        let name = removed == 1 ? "1 clean agent worktree" : "\(removed) clean agent worktrees"
        notice = .removedCopies(
            title: "Deleted \(name)",
            detail: detail,
            undo: DeleteUndo(batch: batch, name: name)
        )
    }

    /// Reads `going` again as Delete would and moves it to the trash when it is still as the
    /// confirmation saw it; a Claude lock whose process is gone is cleared first.
    private func trashIfStillClean(
        _ going: CopyCleanupPlan.Going,
        plan: CopyCleanupPlan,
        batch: UUID,
        app: AppStore
    ) async -> CleanupOutcome {
        let copy = going.copy
        let key = PathKey.normalized(copy.path)
        // A Delete of the user's on the same copy has it already.
        guard finishingByUser.insert(key).inserted else { return .changed }
        defer { finishingByUser.remove(key) }
        // Its merged agent files go to its parent first; edits still not carried keep it.
        await syncAgentFiles(of: copy)
        guard await !uncarriedAgentFiles(of: copy).keepsCopy else { return .changed }
        var snapshot: RemovalSnapshot
        let changesOnly: Bool
        do {
            // Asked again: the parent's branch may have moved since the confirmation.
            let hold = try await hold(of: going.head, in: plan.parentBranch)
            guard hold.holdsAll else { return .changed }
            changesOnly = hold != .inHistory
            // At a tip whose changes only are in the parent's branch, the snapshot counts it merged
            // there, as Delete does for a squashed tip.
            snapshot = try await RemovalContext(project: self, base: plan.parentBranch)
                .snapshot(of: copy.path, mergedTip: changesOnly ? going.head : nil)
        } catch {
            Self.log.error("Reading a copy for Clean up failed: \(String(describing: error), privacy: .private)")
            return .failed(String(describing: error))
        }
        // Re-check after await: an agent may have committed, changed files or started working there
        // since the confirmation, or the copy may have left the row. Clean up stops nothing: a process an
        // agent left there keeps the copy too.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == going.head, member.busy.allSatisfy({ $0 == .claudeLock(alive: false) }),
            member.branch == nil ? member.uniqueCommits == 0 : member.mergedIntoBase,
            agentWorktrees[plan.parentPath]?.contains(where: { $0 === copy }) == true, !isInUse(copy)
        else { return .changed }
        // `branch -d` refuses a branch git does not see merged: `-D` at this tip, verified again at the
        // purge.
        snapshot.squashedAtTip = changesOnly
        guard case .success(.steps(let steps)) = snapshot.plan(RemovalChoice(deleteBranch: .ifMerged)) else {
            return .changed
        }
        let result = await services.worktrees.remove(
            plan: steps,
            in: project.root,
            preferences: app.preferences(for: project.root),
            trash: TrashRequest(
                root: worktreeLayout?.root,
                batch: batch,
                mergedInto: changesOnly ? plan.parentBranch : nil,
                // `-d` asks the parent's branch, as the snapshot did: a workspace's HEAD, not main's.
                branchCheckFolder: plan.parentPath
            )
        )
        app.trash.keep(result.trashed, batch: batch)
        guard result.stopped else { return .removed }
        let reason = result.steps.lazy.compactMap { done -> String? in
            guard !done.step.continuesOnFailure, case .failed(let reason) = done.outcome else { return nil }
            return reason
        }.first
        return .failed(reason ?? "git stopped the removal")
    }
}
