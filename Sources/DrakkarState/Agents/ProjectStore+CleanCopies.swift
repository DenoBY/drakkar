import DrakkarCore
import DrakkarServices
import Foundation

/// An agent's copy Clean up leaves, with why.
package struct StayingCopy: Hashable {
    /// Why the copy stays.
    package enum Reason: Hashable {
        /// An agent, a process or a Drakkar tab works there.
        case inUse
        /// It holds what its parent lacks: lines, uncommitted files or commits.
        case work(additions: Int, deletions: Int, uncommitted: Int, commits: Int)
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
    case clean(head: String)
    case inUse
    case work(commits: Int)
}

extension ProjectStore {
    // MARK: - Clean up

    /// The copies under `parentPath` that hold nothing their parent lacks and that nothing uses, as the
    /// last check of the group saw them; `nil` before any was checked (``refreshBusy()``).
    ///
    /// Clean up reads them again before it asks and before each goes.
    package func cleanCopyCount(under parentPath: URL) -> Int? {
        let copies = (agentWorktrees[parentPath] ?? []).filter { $0.availability == .present }
        guard copies.contains(where: { $0.busyReasons != nil }) else { return nil }
        return copies.filter(looksClean).count
    }

    /// True when the last check found `copy` clean and unused: no uncommitted files, no commits or
    /// lines its parent lacks, no process, lock or tab there.
    private func looksClean(_ copy: WorkspaceModel) -> Bool {
        copy.busyReasons != nil && copy.uncommittedCount == 0 && !copy.isBusy && copy.copyState == .clean
            && tabs(for: copy).isEmpty
    }

    /// Reads every copy under `parentPath` afresh and splits them into those Clean up removes and those
    /// it leaves; `nil` when the row has no copies.
    ///
    /// A copy goes only when it has no uncommitted files, every commit it is on is in the parent's
    /// branch, nothing works there (a process, a Claude lock, a Drakkar tab, a subagent or workflow
    /// agent that has not stopped) and no worktree is nested in it. It works the same for copies
    /// without Drakkar's marker, such as `wf_…` ones of older Claude Code workflows: git decides.
    /// Without a clean copy it says so in a notice: the confirmation would have nothing to ask.
    package func planCleanup(under parentPath: URL) async -> CopyCleanupPlan? {
        guard agentWorktrees[parentPath]?.isEmpty == false else { return nil }
        let parentBranch = countBase(of: parentPath)
        await refreshBusy()
        var going: [CopyCleanupPlan.Going] = []
        var staying: [StayingCopy] = []
        for copy in agentWorktrees[parentPath] ?? [] where copy.availability == .present {
            switch await verdict(on: copy, parentBranch: parentBranch) {
            case .clean(let head):
                going.append(CopyCleanupPlan.Going(copy: copy, head: head))
            case .inUse:
                staying.append(StayingCopy(name: copy.folderName, reason: .inUse))
            case .work(let commits):
                let reason = StayingCopy.Reason.work(
                    additions: copy.additions,
                    deletions: copy.deletions,
                    uncommitted: copy.uncommittedCount ?? 0,
                    commits: max(commits, copy.uniqueCommits ?? 0)
                )
                staying.append(StayingCopy(name: copy.folderName, reason: reason))
            }
        }
        if going.isEmpty {
            notice = .done(title: "No clean agent worktrees", detail: "Each one holds work or is in use.")
        }
        return CopyCleanupPlan(parentPath: parentPath, parentBranch: parentBranch, going: going, staying: staying)
    }

    /// Reads whether `copy` is clean against `parentBranch` and free.
    private func verdict(on copy: WorkspaceModel, parentBranch: String) async -> CleanupVerdict {
        if isInUse(copy) { return .inUse }
        guard looksClean(copy) else { return .work(commits: 0) }
        let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
        guard inside.isEmpty else { return .work(commits: 0) }
        do {
            let status = try await services.git.status(in: copy.path)
            guard status.changes.isEmpty, let head = status.head else { return .work(commits: 0) }
            let beyond = try await services.git.commitCount("\(parentBranch)..\(head)", in: project.root)
            // Re-check after await: a tab may have opened there meanwhile.
            if isInUse(copy) { return .inUse }
            return beyond == 0 ? .clean(head: head) : .work(commits: beyond)
        } catch {
            Self.log.error("Reading a copy for Clean up failed: \(String(describing: error), privacy: .private)")
            return .work(commits: 0)
        }
    }

    /// True when something may still work in `copy`: what the last check found there, a Drakkar tab,
    /// or a subagent or workflow agent that has not stopped.
    private func isInUse(_ copy: WorkspaceModel) -> Bool {
        if copy.isBusy || copy.copyState == .working || !tabs(for: copy).isEmpty { return true }
        guard let app else { return false }
        if let marker = subagentMarker(of: copy),
            app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
        {
            return true
        }
        return app.subagentActivity.runsWorkflowAgent(at: copy.path)
    }

    /// Moves the clean copies of `plan` to the trash under one batch, so one Undo brings them all back
    /// for 2 minutes; a copy that changed since the confirmation stays.
    ///
    /// Each copy is read again right before it goes (GIT-4). Its branch is deleted at the purge with
    /// `-d` only, which keeps any commit no other branch holds.
    package func runCleanup(_ plan: CopyCleanupPlan) async {
        guard let app, !plan.going.isEmpty, !isCleaningCopies else { return }
        isCleaningCopies = true
        defer { isCleaningCopies = false }
        let batch = UUID()
        var removed = 0
        var changed: [String] = []
        for going in plan.going {
            if await trashIfStillClean(going, plan: plan, batch: batch, app: app) {
                removed += 1
            } else {
                changed.append(going.copy.folderName)
            }
        }
        if removed > 0 { noteWorkspaceRemoved() }
        await refreshGit()
        let detail = changed.isEmpty ? nil : "Changed since, so they stay: " + changed.joined(separator: ", ") + "."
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
    /// confirmation saw it; false when it changed, got busy or could not be removed.
    private func trashIfStillClean(
        _ going: CopyCleanupPlan.Going,
        plan: CopyCleanupPlan,
        batch: UUID,
        app: AppStore
    ) async -> Bool {
        let copy = going.copy
        let key = PathKey.normalized(copy.path)
        // A Delete of the user's on the same copy has it already.
        guard finishingByUser.insert(key).inserted else { return false }
        defer { finishingByUser.remove(key) }
        let snapshot: RemovalSnapshot
        do {
            snapshot = try await RemovalContext(project: self, base: plan.parentBranch)
                .snapshot(of: copy.path, mergedTip: nil)
        } catch {
            Self.log.error("Reading a copy for Clean up failed: \(String(describing: error), privacy: .private)")
            return false
        }
        // Re-check after await: an agent may have committed, changed files or started working there
        // since the confirmation, or the copy may have left the row.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == going.head, !member.busy.contains(where: \.needsConfirmation),
            member.branch == nil ? member.uniqueCommits == 0 : member.mergedIntoBase,
            agentWorktrees[plan.parentPath]?.contains(where: { $0 === copy }) == true, !isInUse(copy),
            case .success(.steps(let steps)) = snapshot.plan(RemovalChoice(deleteBranch: .ifMerged))
        else { return false }
        let result = await services.worktrees.remove(
            plan: steps,
            in: project.root,
            preferences: app.preferences(for: project.root),
            trash: TrashRequest(root: worktreeLayout?.root, batch: batch)
        )
        app.trash.keep(result.trashed, batch: batch)
        return !result.stopped
    }
}
