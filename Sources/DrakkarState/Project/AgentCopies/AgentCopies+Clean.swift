import DrakkarModel
import DrakkarServices
import Foundation

/// An agent's copy Clean up leaves, with why.
package struct StayingCopy: Hashable {
    /// Why the copy stays.
    package enum Reason: Hashable {
        /// An agent, a process or a Drakkar tab works there.
        case inUse
        /// A live agent's process or another tool keeps it locked: `locked by claude (pid 412)`,
        /// `locked: <its reason>`. A lock whose agent's process is gone does not keep it.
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
        /// The copy of each project of a subagent's copy of a workspace of several repositories, which go
        /// with it; empty for a copy of one repository.
        var parts: [GroupCopyPart] = []
    }

    /// The copy the agents' copies were made from: the main checkout or a workspace.
    package let parentPath: URL
    /// The branch that holds every commit of the copies that go: the parent's.
    package let parentBranch: String
    package let going: [Going]
    package let staying: [StayingCopy]
}

/// One project's copy of a subagent's copy of a workspace of several repositories as Clean up read it.
struct GroupCopyPart {
    /// The store that lists it.
    let store: any GroupCopyLister
    let going: CopyCleanupPlan.Going
    /// The project's worktree it was made from, which its store lists it under.
    let parentPath: URL
    /// The branch that holds its commits: its parent's.
    let parentBranch: String
}

/// What a fresh read of every project's copy of a subagent's copy of several repositories says for Clean up.
private enum GroupCleanupVerdict {
    case going(CopyCleanupPlan.Going)
    /// Why the first project's copy that is not clean keeps the whole copy.
    case staying(StayingCopy.Reason)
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

extension AgentCopies {
    // MARK: - Clean up

    /// The copies of the row under `parentPath` that hold nothing their parent lacks and that nothing
    /// uses, as the last check of the group saw them; `nil` before any was checked
    /// (``ProjectWorktrees/refreshBusy(workRead:)``, which a refresh runs for copies it lists first).
    ///
    /// Clean up reads them again before it asks and before each goes.
    ///
    /// - Parameters:
    ///   - parentPath: The copy the agents' copies were made from.
    ///   - tab: The tab whose row it is (``agentWorktrees(under:tab:)``); `nil` for the parent's own row.
    /// - Returns: How many of the row's copies Clean up would remove, `nil` before any was checked.
    package func cleanCopyCount(under parentPath: URL, tab: UUID? = nil) -> Int? {
        let copies = agentWorktrees(under: parentPath, tab: tab).filter { $0.availability == .present }
        guard copies.contains(where: wasChecked) else { return nil }
        return copies.filter(looksClean).count
    }

    /// True once a check read who uses `copy`; a subagent's copy of several repositories, once one read
    /// each project's copy.
    private func wasChecked(_ copy: WorkspaceModel) -> Bool {
        guard let group = groupCopy(of: copy) else { return copy.busyReasons != nil }
        return !group.parts.isEmpty && group.parts.allSatisfy { $0.copy.busyReasons != nil }
    }

    /// ``looksOwnClean(_:)`` of `copy`; a subagent's copy of several repositories looks clean when the copy of
    /// every project does and no tab runs in its folder, which the projects' stores do not see.
    private func looksClean(_ copy: WorkspaceModel) -> Bool {
        guard let group = groupCopy(of: copy) else { return looksOwnClean(copy) }
        guard let app, !group.parts.isEmpty, !app.groupsApp.holdsTabs(inside: group.folder, of: group.group) else {
            return false
        }
        return group.parts.allSatisfy { $0.store.agentCopies.looksOwnClean($0.copy) }
    }

    /// True when the last check found `copy` clean and unused: no uncommitted files or agent-file edits
    /// not carried, no commits or lines its parent lacks (commits whose changes the parent has, squashed
    /// or cherry-picked, count as its own), no process, live lock, tab or running subagent there.
    ///
    /// A copy whose commits only another branch holds, such as a pushed one, is not clean: Clean up
    /// would keep it.
    private func looksOwnClean(_ copy: WorkspaceModel) -> Bool {
        guard copy.busyReasons != nil, copy.uncommittedCount == 0, copy.commitsAhead == 0 || copy.changesInParent,
            !copy.isBusy, model.tabs(for: copy).isEmpty
        else { return false }
        let state = ownCopyState(of: copy)
        return state == .clean || state == .merged
    }

    /// Reads every copy of the row under `parentPath` afresh and splits them into those Clean up removes
    /// and those it leaves; `nil` when the row has no copies.
    ///
    /// A copy goes only when it has no uncommitted files or agent-file edits not carried, every commit it
    /// is on is in the parent's branch or merging it there would change no file (``AgentCopies/hold(of:in:)``),
    /// nothing works there (a process, an agent's lock, a Drakkar tab, a subagent or workflow agent its
    /// agent still runs) and no worktree is nested in it. It works the same for copies without
    /// Drakkar's marker, such as `wf_…` ones of older Claude Code workflows: git decides.
    /// Without a clean copy it says so in a notice: the confirmation would have nothing to ask.
    ///
    /// - Parameters:
    ///   - parentPath: The copy the agents' copies were made from.
    ///   - tab: The tab whose row it is (``agentWorktrees(under:tab:)``); `nil` for the parent's own row.
    /// - Returns: The copies that go and those that stay, `nil` when the row has none.
    package func planCleanup(under parentPath: URL, tab: UUID? = nil) async -> CopyCleanupPlan? {
        guard !agentWorktrees(under: parentPath, tab: tab).isEmpty else { return nil }
        guard let delegate else { return nil }
        let parentBranch = delegate.countBase(of: parentPath)
        await delegate.refreshBusy(workRead: [])
        var going: [CopyCleanupPlan.Going] = []
        var staying: [StayingCopy] = []
        // Re-read after await: the refresh may have listed or dropped copies.
        for copy in agentWorktrees(under: parentPath, tab: tab) where copy.availability == .present {
            if let group = groupCopy(of: copy) {
                switch await cleanupVerdict(on: copy, group) {
                case .going(let whole): going.append(whole)
                case .staying(let reason): staying.append(StayingCopy(name: copy.folderName, reason: reason))
                }
                continue
            }
            let verdict = await verdict(on: copy, parentBranch: parentBranch)
            if case .clean(let head) = verdict {
                going.append(CopyCleanupPlan.Going(copy: copy, head: head))
            } else if let reason = reason(for: verdict, of: copy) {
                staying.append(StayingCopy(name: copy.folderName, reason: reason))
            }
        }
        if going.isEmpty {
            let detail = Self.whyStaying(staying, parentBranch: parentBranch)
            delegate.notice = .done(title: "No clean agent worktrees", detail: detail)
        }
        return CopyCleanupPlan(parentPath: parentPath, parentBranch: parentBranch, going: going, staying: staying)
    }

    /// Why `verdict` keeps `copy`, `nil` for a clean one.
    private func reason(for verdict: CleanupVerdict, of copy: WorkspaceModel) -> StayingCopy.Reason? {
        switch verdict {
        case .clean:
            nil
        case .inUse:
            .inUse
        case .locked(let note):
            .locked(note)
        case .work(let commits):
            .work(
                additions: copy.additions,
                deletions: copy.deletions,
                uncommitted: copy.uncommittedCount ?? 0,
                commits: max(commits, copy.uniqueCommits ?? 0, copy.commitsAhead ?? 0),
                agentFiles: copy.agentFileEdits
            )
        }
    }

    /// Reads the copy of every project of the subagent's copy `group`, shown as `row`, afresh as
    /// ``verdict(on:parentBranch:)`` reads a copy of one: it goes only as a whole, when each one is clean and
    /// no tab runs in its folder, and the first project's copy that is not clean tells why it stays.
    private func cleanupVerdict(on row: WorkspaceModel, _ group: GroupCopy) async -> GroupCleanupVerdict {
        guard let app else { return .staying(.inUse) }
        let onDisk = await model.services.worktrees.groupCopyProjects(in: group.folder).count
        var stores: [any GroupCopyLister] = []
        for part in group.parts where !stores.contains(where: { $0 === part.store }) { stores.append(part.store) }
        for store in stores where store.agentCopies !== self { await store.worktrees.refreshBusy() }
        // Re-read after await: a project's copy may have gone, or a tab opened in the folder.
        let parts = app.groupsApp.groupCopyParts(in: group.folder, of: group.group)
        // A project's copy no store lists yet is being made: the copy is its subagent's.
        guard !parts.isEmpty, parts.count == onDisk, !app.groupsApp.holdsTabs(inside: group.folder, of: group.group)
        else {
            return .staying(.inUse)
        }
        var going: [GroupCopyPart] = []
        for part in parts {
            let store = part.store
            let parent = store.model.agentWorktrees.first { $0.value.contains { $0 === part.copy } }
            guard let parentPath = parent?.key else { return .staying(.inUse) }
            let parentBranch = store.worktrees.countBase(of: parentPath)
            let verdict = await store.agentCopies.verdict(on: part.copy, parentBranch: parentBranch)
            guard case .clean(let head) = verdict else {
                return .staying(store.agentCopies.reason(for: verdict, of: part.copy) ?? .inUse)
            }
            let checked = CopyCleanupPlan.Going(copy: part.copy, head: head)
            going.append(
                GroupCopyPart(store: store, going: checked, parentPath: parentPath, parentBranch: parentBranch)
            )
        }
        return .going(CopyCleanupPlan.Going(copy: row, head: going[0].going.head, parts: going))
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
    /// An agent's lock whose process is gone is left out: removal clears it.
    private func lockNote(of copy: WorkspaceModel) -> String? {
        for reason in copy.busyReasons ?? [] {
            switch reason {
            case .agentLock(let agent, alive: true):
                if case .agentLock(let lock) = copy.lock { return "locked by \(agent.displayName) (pid \(lock.pid))" }
                return "locked by \(agent.displayName)"
            case .foreignLock(let text):
                return text.isEmpty ? "locked" : "locked: \(text)"
            case .process, .drakkarTab, .agentLock(_, alive: false), .setup, .leftBehind, .unchecked:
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
        guard looksOwnClean(copy) else { return .work(commits: 0) }
        let inside = watch.nested(in: copy.path)
        guard inside.isEmpty else { return .work(commits: 0) }
        do {
            let status = try await model.services.git.status(in: copy.path)
            guard status.changes.isEmpty, let head = status.head else { return .work(commits: 0) }
            let hold = try await self.hold(of: head, in: parentBranch)
            // Re-check after await: a tab may have opened there meanwhile.
            if isInUse(copy) { return .inUse }
            return hold.holdsAll ? .clean(head: head) : .work(commits: hold.missing)
        } catch {
            Self.log.error("Reading a copy for Clean up failed", error: error)
            return .work(commits: 0)
        }
    }

    /// True when something may still work in `copy`: what the last check found there, a Drakkar tab,
    /// or a subagent or workflow agent that works there (``runsAgent(_:)``), as its row says `working`.
    private func isInUse(_ copy: WorkspaceModel) -> Bool {
        copy.isBusy || ownCopyState(of: copy) == .working || !model.tabs(for: copy).isEmpty
    }

    /// Moves the clean copies of `plan` to the trash under one batch, so one Undo brings them all back
    /// for 2 minutes; a copy that changed since the confirmation stays.
    ///
    /// Each copy is read again right before it goes (GIT-4). Its branch is deleted at the purge with
    /// `-d`, which keeps any commit no other branch holds; a branch whose changes only are in the
    /// parent's goes with `-D`, and only while it is at the same tip and the parent's branch still
    /// holds it. A copy git or the trash refused is named in the notice with the reason.
    package func runCleanup(_ plan: CopyCleanupPlan) async {
        guard let app, !plan.going.isEmpty, !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }
        let batch = UUID()
        var removed = 0
        var changed: [String] = []
        var failed: [String] = []
        var others: [any GroupCopyLister] = []
        for going in plan.going {
            for part in going.parts
            where part.store.agentCopies !== self && !others.contains(where: { $0 === part.store }) {
                others.append(part.store)
            }
            let outcome =
                going.parts.isEmpty
                ? await trashIfStillClean(
                    going,
                    parentPath: plan.parentPath,
                    parentBranch: plan.parentBranch,
                    batch: batch,
                    app: app
                )
                : await trashGroupCopy(going, batch: batch, app: app)
            switch outcome {
            case .removed:
                removed += 1
            case .changed:
                changed.append(going.copy.folderName)
            case .failed(let reason):
                failed.append("\(going.copy.folderName) not deleted: \(reason)")
            }
        }
        if removed > 0 { watch.noteWorkspacesChanged() }
        for store in others {
            store.watch.noteWorkspacesChanged()
            await store.refreshGit()
        }
        await delegate?.refreshGit()
        var details = failed
        if !changed.isEmpty { details.append("Changed since, so they stay: " + changed.joined(separator: ", ") + ".") }
        let detail = details.isEmpty ? nil : details.joined(separator: " ")
        guard removed > 0 else {
            delegate?.notice = .failure(title: "No agent worktrees deleted", detail: detail ?? "")
            return
        }
        let name = plural(removed, "clean agent worktree")
        delegate?.notice = .removedCopies(
            title: "Deleted \(name)",
            detail: detail,
            isPartial: !failed.isEmpty || !changed.isEmpty,
            undo: DeleteUndo(batch: batch, name: name)
        )
    }

    /// Moves the copy of every project of a subagent's copy of a workspace of several repositories to the
    /// trash, deepest first as the root's own copy holds the others, then its folder when only links are
    /// left in it.
    ///
    /// Every project's copy is read again first, and each again right before it goes: one that changed
    /// keeps the copies not gone yet.
    private func trashGroupCopy(
        _ going: CopyCleanupPlan.Going,
        batch: UUID,
        app: any AgentCopiesApp
    ) async -> CleanupOutcome {
        guard let group = groupCopy(of: going.copy) else { return .changed }
        let key = PathKey.normalized(group.folder)
        // The removal on the hooks' events takes the copy as a whole too: one of them at a time.
        guard app.groupsApp.removingGroupCopies.insert(key).inserted else { return .changed }
        defer { app.groupsApp.removingGroupCopies.remove(key) }
        for part in going.parts {
            let verdict = await part.store.agentCopies.verdict(on: part.going.copy, parentBranch: part.parentBranch)
            guard case .clean(let head) = verdict, head == part.going.head else { return .changed }
        }
        let depth = { (part: GroupCopyPart) in part.going.copy.path.pathComponents.count }
        for part in going.parts.sorted(by: { depth($0) > depth($1) }) {
            // Re-check right before each: a tab may have opened in the folder meanwhile.
            guard !app.groupsApp.holdsTabs(inside: group.folder, of: group.group) else { return .changed }
            let outcome = await part.store.agentCopies.trashIfStillClean(
                part.going,
                parentPath: part.parentPath,
                parentBranch: part.parentBranch,
                batch: batch,
                app: app
            )
            guard case .removed = outcome else { return outcome }
        }
        guard !going.parts.contains(where: { PathKey.normalized($0.going.copy.path) == key }) else { return .removed }
        do {
            _ = try await model.services.worktrees.removeGroupCopyFolderIfOnlyLinks(group.folder)
        } catch {
            Self.log.error("Removing a copy's folder failed", error: error)
        }
        return .removed
    }

    /// Reads `going` again as Delete would and moves it to the trash when it is still as the
    /// confirmation saw it; an agent's lock whose process is gone is cleared first.
    ///
    /// - Parameters:
    ///   - going: The copy as the confirmation saw it.
    ///   - parentPath: The copy it was made from, which it must still be listed under.
    ///   - parentBranch: The branch that holds its commits.
    ///   - batch: The trash batch one Undo brings back.
    ///   - app: Keeps the trashed folders for Undo.
    /// - Returns: Whether the copy went, changed since, or failed to go.
    private func trashIfStillClean(
        _ going: CopyCleanupPlan.Going,
        parentPath: URL,
        parentBranch: String,
        batch: UUID,
        app: any AgentCopiesApp
    ) async -> CleanupOutcome {
        let copy = going.copy
        let key = PathKey.normalized(copy.path)
        // A Delete of the user's on the same copy has it already.
        guard removals.finishingByUser.insert(key).inserted else { return .changed }
        defer { removals.finishingByUser.remove(key) }
        // Its merged agent files go to its parent first; edits still not carried keep it.
        await syncAgentFiles(of: copy)
        guard await !uncarriedAgentFiles(of: copy).keepsCopy else { return .changed }
        var snapshot: RemovalSnapshot
        let changesOnly: Bool
        do {
            // Asked again: the parent's branch may have moved since the confirmation.
            let hold = try await self.hold(of: going.head, in: parentBranch)
            guard hold.holdsAll, let context = delegate?.removalContext(base: parentBranch) else { return .changed }
            changesOnly = hold != .inHistory
            // At a tip whose changes only are in the parent's branch, the snapshot counts it merged
            // there, as Delete does for a squashed tip.
            snapshot = try await context.snapshot(of: copy.path, mergedTip: changesOnly ? going.head : nil)
        } catch {
            Self.log.error("Reading a copy for Clean up failed", error: error)
            return .failed(ErrorText.of(error))
        }
        // Re-check after await: an agent may have committed, changed files or started working there
        // since the confirmation, or the copy may have left the row. Clean up stops nothing: a process an
        // agent left there keeps the copy too.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == going.head, member.busy.allSatisfy(\.isDeadAgentLock),
            member.branch == nil ? member.uniqueCommits == 0 : member.mergedIntoBase,
            model.agentWorktrees[parentPath]?.contains(where: { $0 === copy }) == true, !isInUse(copy)
        else { return .changed }
        // `branch -d` refuses a branch git does not see merged: `-D` at this tip, verified again at the
        // purge.
        snapshot.squashedAtTip = changesOnly
        guard case .success(.steps(let steps)) = snapshot.plan(RemovalChoice(deleteBranch: .ifMerged)) else {
            return .changed
        }
        let root = model.project.root
        let result = await model.services.worktrees.remove(
            plan: steps,
            in: root,
            preferences: app.preferencesApp.preferences(for: root),
            trash: TrashRequest(
                root: watch.worktreeLayout?.root,
                batch: batch,
                mergedInto: changesOnly ? parentBranch : nil,
                // `-d` asks the parent's branch, as the snapshot did: a workspace's HEAD, not main's.
                branchCheckFolder: parentPath,
                branchTips: snapshot.branchTips
            ),
            projects: nil
        )
        app.trash.keep(result.trashed, batch: batch)
        guard result.stopped else { return .removed }
        return .failed(result.stopReason ?? "git stopped the removal")
    }
}
