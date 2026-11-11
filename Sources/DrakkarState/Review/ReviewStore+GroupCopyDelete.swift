import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Delete of a subagent's copy of a workspace of a folder of several repositories, which this Mac's host reads and
/// runs: the copy of every project, each by the rules of its own repository, into one trash batch, then the copy's
/// folder; one Undo brings all of it back. A copy goes only as a whole, as Clean up takes it.
extension ReviewStore {
    /// Reads what Delete of the subagent's copy shown as the row `row` removes, through this Mac's host: the copy of
    /// every project, its work measured against the branch of the worktree it was made from.
    ///
    /// - Returns: The facts, `nil` when the row stands for no such copy.
    /// - Throws: Why the host could not read them.
    package func groupCopyDeleteFacts(of row: WorkspaceModel) async throws -> GroupDeleteFacts? {
        guard let project, let app = project.app, let copy = project.groupCopy(of: row) else { return nil }
        var request = try await groupDeleteRequest(of: row, group: copy.group, caller: "")
        request.copy = copy.folder
        let answer = try await app.hostDeletes(of: project).groupFacts(request)
        // Re-check after await: the copy may have gone meanwhile.
        guard project.groupCopy(of: row) != nil else { return nil }
        switch answer {
        case .facts(let read): return groupCopyDeleteFacts(read, of: row, folder: copy.folder)
        case .refused(let refusal): throw GroupDeleteRefusal(reason: refusal.reason)
        }
    }

    /// The dialog's facts of the copy shown as `row` from what this Mac's host read: a copy has no agent of its own
    /// tab, nor a teardown.
    private func groupCopyDeleteFacts(_ read: GroupDeleteDialogFacts, of row: WorkspaceModel, folder: URL)
        -> GroupDeleteFacts
    {
        let removal = { (part: GroupRemovalPart) -> ProjectRemoval? in
            let snapshot = part.snapshot
            guard let removed = snapshot.targetMember else { return nil }
            return ProjectRemoval(
                projectRoot: part.projectRoot,
                base: part.base,
                removed: removed,
                children: snapshot.members.filter { !snapshot.isTarget($0) },
                teardown: nil,
                agent: nil,
                agentBusy: false,
                snapshot: snapshot
            )
        }
        return GroupDeleteFacts(
            workspace: row,
            group: read.group,
            members: read.read.members.compactMap(removal),
            root: read.read.root.flatMap(removal),
            keptFiles: [],
            defaultChoice: read.defaultChoice,
            copyFolder: folder,
            hostKey: read.key
        )
    }

    /// Opens Delete of the subagent's copy shown as `row` once every project's copy is read; `nil`, with a
    /// notice when git failed, when there is nothing to delete.
    package func freshGroupCopyDeleteFacts(of row: WorkspaceModel) async -> GroupDeleteFacts? {
        do {
            guard let facts = try await groupCopyDeleteFacts(of: row) else {
                notice = .failure(title: "\(row.name) not deleted", detail: "No project's copy is listed in it.")
                return nil
            }
            return facts
        } catch let refusal as GroupDeleteRefusal {
            notice = .failure(title: "\(row.name) not deleted", detail: refusal.reason)
            return nil
        } catch {
            notice = .failure(title: "\(row.name) not deleted", detail: Self.removalMessage(error))
            return nil
        }
    }

    /// Deletes the subagent's copy of `facts` as the user confirmed it, through this Mac's host: every project's copy is
    /// read again first, and nothing goes when one changed beyond what `facts` showed; then each goes, deepest first,
    /// into one trash batch, and the folder once only links to the root are left in it.
    func runGroupCopyDelete(_ facts: GroupDeleteFacts, choice: RemovalChoice) async {
        guard let project, let app = project.app, let folder = facts.copyFolder, let hostKey = facts.hostKey,
            !isRunning
        else { return }
        let row = facts.workspace
        let name = row.name
        let key = PathKey.normalized(folder)
        // Clean up and the removal on a subagent's stop take the copy as a whole too: one of them at a time.
        guard app.removingGroupCopies.insert(key).inserted else {
            notice = Self.busyNotice(row, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            app.removingGroupCopies.remove(key)
        }
        if Self.runsSetup(in: facts, app: app) {
            notice = .failure(title: "\(name) not deleted", detail: Self.copySetupRuns)
            return
        }
        var request: GroupDeleteRequest
        do {
            request = try await groupDeleteRequest(of: row, group: facts.group, caller: "")
        } catch {
            notice = .failure(title: "\(name) not deleted", detail: Self.removalMessage(error))
            return
        }
        request.copy = folder
        let id = UUID()
        askedInHost.insert(id)
        deletingInHost[id] = DeletingInHost(workspace: row, group: facts.group, byUser: true, copy: true)
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        let confirmed = GroupDeleteConfirmation(key: hostKey, read: facts.read, choice: choice)
        let done: GroupDeleteDone
        do {
            done = try await app.hostDeletes(of: project).groupDelete(
                request,
                id: id,
                undo: app.trash.undo,
                confirmed: confirmed
            )
        } catch {
            if case .notReached(let reason) = await failedInHost(id, error, name: name) {
                notice = .failure(title: "\(name) not deleted", detail: reason)
            }
            return
        }
        let retired = answered(id)
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            let detail = done.approval.map { "It changed. \($0.change)" } ?? refusal.reason
            notice = .failure(title: "\(name) not deleted", detail: detail)
        case .removed(let removal):
            await showCopy(removal, of: row, folder: folder, retired: retired?.folders)
        case .deferred:
            break
        }
    }

    /// Why the Delete of a subagent's copy waits for a setup in it.
    static let copySetupRuns = "A setup is running in it. Try again once it ends."

    /// Shows what this Mac's host removed of a subagent's copy, project by project: each project's copy as its own
    /// removal, stopping at the first that did not go, then the notice with Undo of the whole copy and the agents of
    /// the folders that stayed back.
    ///
    /// - Parameters:
    ///   - removal: What the host removed.
    ///   - row: The copy's row.
    ///   - folder: The copy's folder.
    ///   - retired: The folders whose tabs the window retired as the host asked before they went; `nil` when it did
    ///     not ask.
    func showCopy(_ removal: GroupRemoval, of row: WorkspaceModel, folder: URL, retired: [URL]?) async {
        guard let project, let app = project.app else { return }
        let batch = removal.batch
        let worktrees = retired ?? removal.combined.folders + [folder]
        // The host asked no one before the folders went: a window that follows no news retires the tabs now.
        if retired == nil { app.retireGroup(Set(worktrees.map(PathKey.normalized)), batch: batch) }
        var touched: [ProjectStore] = []
        var gone = true
        for part in removal.parts {
            app.trash.keepElsewhere(
                part.result.trashed,
                batch: batch,
                undo: app.trash.undo,
                on: app.serverDeletes(of: project)
            )
            if let store = groupStore(at: part.projectRoot) {
                if !touched.contains(where: { $0 === store }) { touched.append(store) }
                store.noteWorkspaceRemoved()
            }
            notice = nil
            if !report(part.result, name: "\(row.name) in \(part.repository)", target: part.base, undo: nil) {
                gone = false
                break
            }
        }
        let told = notice
        for store in touched where store !== project { await store.refreshGit() }
        await project.refreshGit()
        if gone {
            // A branch that stays is told with the Undo of the whole copy.
            var title = "\(row.name) deleted"
            var detail = ""
            if case .deleted(let said, let more, _, _, _)? = told { (title, detail) = (said, more) }
            notice = .deleted(
                title: title,
                detail: detail,
                teardownFailed: false,
                output: nil,
                undo: app.trash.holds(batch) ? DeleteUndo(batch: batch, name: row.name) : nil
            )
        }
        // A folder that stayed keeps its agents, stopped.
        await app.restoreRetiredTabs(batch: batch, in: worktrees)
    }
}
