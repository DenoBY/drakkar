import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A project of a workspace of several repositories with the store that reads its repository and its
/// worktree as that store lists it.
struct GroupMember {
    var place: CopyProject
    var store: ProjectStore
    var worktree: WorkspaceModel
}

extension ProjectStore {
    /// The projects of `workspace`, a workspace of this folder of several repositories, each with the store
    /// that reads it and its worktree there; a project that store does not list yet is left out.
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember] {
        projects(of: workspace).compactMap { place in
            guard let store = store(of: place) else { return nil }
            let key = PathKey.normalized(place.folder)
            guard let worktree = store.copies.first(where: { PathKey.normalized($0.path) == key }) else { return nil }
            return GroupMember(place: place, store: store, worktree: worktree)
        }
    }
}

/// Merge of a workspace of a folder of several repositories, run by this Mac's host (`workspace.groupMerge`): each
/// project with commits into its own target, all of them or none. The window shows the dialog, marks what went in
/// and tells how it went.
extension ReviewStore {
    /// True when `workspace` is a workspace of a folder of several repositories: it merges and pushes project
    /// by project.
    package func isGroup(_ workspace: WorkspaceModel) -> Bool {
        !workspace.isMain && project?.workspaceGroup(of: workspace) != nil
    }

    // MARK: - Availability

    /// The first merge or rebase stopped in a project of the workspace `workspace` of several repositories,
    /// with the project's name; `nil` when none is.
    package func stoppedProject(of workspace: WorkspaceModel) -> (name: String, operation: GitOperation)? {
        guard let project else { return nil }
        for member in project.groupMembers(of: workspace) {
            if let stopped = member.worktree.stoppedOperation { return (member.place.name, stopped) }
        }
        return nil
    }

    /// Why Merge of the workspace `workspace` of several repositories is not offered, `nil` when it is: a
    /// merge or rebase stopped in any of its projects, naming it, then no project with commits.
    package func groupMergeBlock(of workspace: WorkspaceModel) -> FinishBlock? {
        if let stopped = stoppedProject(of: workspace) { return .stoppedIn(stopped.operation, project: stopped.name) }
        guard target === workspace, !projects.isEmpty else { return nil }
        let withCommits = projects.filter { !$0.facts.commits.isEmpty }
        if !withCommits.isEmpty { return squashedIn(withCommits, of: workspace) ? .merged : nil }
        if mergedGroups[Self.key(workspace)] != nil { return .merged }
        return projects.contains { !$0.facts.status.changes.isEmpty } ? .commitFirst : .noCommits
    }

    /// True when every project of `slices` was merged at the tip it is on now: a squash leaves the branch's
    /// own commits outside its target, which then still counts them.
    private func squashedIn(_ slices: [ReviewProjectSlice], of workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        let members = project.groupMembers(of: workspace)
        return slices.allSatisfy { slice in
            guard let row = members.first(where: { $0.place == slice.project })?.worktree else { return false }
            return row.isMerged && row.mergedTip == slice.facts.status.head
        }
    }

    /// The projects of the reviewed workspace of several repositories that have commits to merge, as its
    /// last read found them.
    package var projectsWithCommits: [ReviewProjectSlice] {
        projects.filter { !$0.facts.commits.isEmpty }
    }

    /// How many projects Merge of the reviewed workspace of several repositories names, as
    /// ``GroupFinishCount`` counts them.
    package var groupFinishCount: Int {
        GroupFinishCount.of(
            withCommits: projectsWithCommits.count,
            changed: projects.filter { !$0.facts.status.changes.isEmpty }.count,
            all: targetProjects.count
        )
    }

    /// What the last Merge of the workspace `workspace` of several repositories put in, a line per project:
    /// `api → main`; `nil` when it was not merged here or has commits again.
    package func groupMergedSummary(of workspace: WorkspaceModel) -> String? {
        guard let merged = mergedGroups[Self.key(workspace)], groupMergeBlock(of: workspace) == .merged else {
            return nil
        }
        return merged
    }

    // MARK: - Dialog

    /// Opens the Merge dialog of a workspace of several repositories.
    package func beginGroupMerge(_ workspace: WorkspaceModel) async {
        do {
            guard let facts = try await groupMergeFacts(of: workspace) else { return }
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            show(.groupMerge(facts))
        } catch {
            notice = .failure(title: "Merge not started", detail: ErrorText.of(error))
        }
    }

    /// Reads what a Merge of the workspace `workspace` of several repositories goes by, as this Mac's host reads it.
    ///
    /// - Returns: The facts; `nil` when `workspace` is no such workspace.
    /// - Throws: Git's error, or why the host could not read them.
    func groupMergeFacts(of workspace: WorkspaceModel) async throws -> GroupMergeFacts? {
        guard let project, let app = project.app, let group = project.workspaceGroup(of: workspace) else { return nil }
        await notesReady()
        let request = try await groupMergeRequest(of: workspace, group: group, caller: "")
        let read: GroupMergeDialogFacts
        switch try await app.hostDeletes(of: project).groupMergeFacts(request) {
        case .facts(let facts): read = facts
        case .refused(let reason): throw HostReadFailure(description: reason)
        case .failed(let failure): throw failure.git ?? HostReadFailure(description: failure.reason)
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return nil }
        return groupMergeFacts(read, of: workspace, group: group)
    }

    /// The dialog's facts of `workspace` from what this Mac's host read: each project with the store that reads it and
    /// its worktree there; a project that store does not list yet is left out.
    private func groupMergeFacts(_ read: GroupMergeDialogFacts, of workspace: WorkspaceModel, group: WorkspaceGroup)
        -> GroupMergeFacts
    {
        let members = project?.groupMembers(of: workspace) ?? []
        let projects = read.projects.compactMap { part -> GroupFinishProject? in
            let key = PathKey.normalized(part.folder)
            guard let member = members.first(where: { PathKey.normalized($0.place.folder) == key }) else { return nil }
            var into = part.into
            into.folder = listedPath(of: into.folder)
            return GroupFinishProject(
                place: member.place,
                worktree: member.worktree,
                store: member.store,
                branch: part.branch,
                into: into,
                commits: part.commits,
                tip: part.tip,
                uncommittedInTarget: part.uncommittedInTarget
            )
        }
        var facts = GroupMergeFacts(
            workspace: workspace,
            branch: read.branch,
            projects: projects,
            leftOut: read.leftOut,
            refusal: read.refusal,
            unsentNotes: notes(of: workspace).count
        )
        facts.read = read
        facts.group = group
        return facts
    }

    /// What this Mac's host needs of a Merge of the workspace of several repositories `group` that only the window
    /// knows: as for its Delete, with the names the window gives the projects and their folders, and the session's
    /// title.
    func groupMergeRequest(of workspace: WorkspaceModel, group: WorkspaceGroup, caller: String) async throws
        -> GroupMergeRequest
    {
        guard let project else { throw CancellationError() }
        var names: [String: String] = [:]
        for store in [project] + project.members { names.merge(store.mergePlaceNames()) { first, _ in first } }
        return GroupMergeRequest(
            delete: try await groupDeleteRequest(of: workspace, group: group, caller: caller),
            names: names,
            sessionTitle: project.tab(for: workspace)?.agentPane?.sessionTitle,
            projects: project.projects(of: workspace).map {
                GroupMergeRequest.NamedProject(project: $0.root, name: $0.name)
            }
        )
    }

    /// Reads one project of a workspace of several repositories: its branch and tip, where it merges and
    /// the commits that would go there.
    ///
    /// - Returns: What was read; `nil` when the worktree has no branch checked out.
    func finishProject(_ member: GroupMember) async throws -> GroupFinishProject? {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await git.status(in: member.place.folder)
        guard let branch = status.branch ?? member.worktree.branch else { return nil }
        // A base checked out nowhere is merged into only once read as a local branch.
        await member.store.readLocalBranches()
        let into = member.store.mergeTarget(of: member.worktree)
        let commits = try await git.log(
            LogQuery(scope: .revisions(["\(into.branch)..\(branch)"])),
            in: member.place.folder
        )
        return GroupFinishProject(
            place: member.place,
            worktree: member.worktree,
            store: member.store,
            branch: branch,
            into: into,
            commits: commits,
            tip: status.head,
            uncommittedInTarget: try await uncommittedInTarget(into)
        )
    }

    /// Uncommitted files of the folder a project's merge goes into, the other projects' folders and the
    /// links to the root's files left out when that folder is a copy of the folder of several; none for a
    /// merge without a folder.
    private func uncommittedInTarget(_ into: MergeTarget) async throws -> Int {
        guard let project else { throw CancellationError() }
        guard into.checkout == .inFolder else { return 0 }
        let key = PathKey.normalized(into.folder)
        let copy =
            into.isParent
            ? project.groupWorkspace(withMemberAt: into.folder)
            : project.main
        if let copy {
            let places = project.projects(of: copy)
            if let place = places.first(where: { PathKey.normalized($0.folder) == key }) {
                return try await project.status(of: place, in: copy, among: places).changes.count
            }
        }
        return try await project.services.git.status(in: into.folder).changes.count
    }

    /// Merges the workspace of the open Merge dialog of several repositories in this Mac's host, all of its projects
    /// with commits or none; deletes it afterwards when asked and nothing would be lost.
    ///
    /// - Parameters:
    ///   - way: A merge commit or a squash in every project; a rebase is refused, as a rebased branch cannot be put
    ///     back should a later project fail.
    ///   - deleteAfter: Deletes the workspace and its branches after a merge that went in whole.
    package func runGroupMerge(_ way: MergeWay = .mergeCommit, deleteAfter: Bool) async {
        guard case .groupMerge(var facts) = dialog, !isRunning, facts.refusal == nil, way != .rebase else { return }
        facts.way = way
        let generation = dialogGeneration
        guard let asked = await mergeGroupClaimed(facts, deleteAfter: deleteAfter, dialog: generation) else { return }
        await finishGroupMerge(facts, asked: asked, deleteAfter: deleteAfter, caller: nil, dialog: generation)
    }

    /// What a Merge of a workspace of several repositories asked of this Mac's host came to.
    struct GroupMergeAsk {
        /// The host's answer; `nil` when it was lost.
        var done: GroupMergeDone?
        /// Why the answer was lost.
        var lost: HostError?
        /// The id of the Delete after the merge, named in the host's ask before its folders go.
        var delete: UUID
    }

    /// Runs the merge of `facts` the Merge dialog shown as `generation` asks for in this Mac's host, with the workspace
    /// and every project's worktree taken for it.
    ///
    /// - Returns: What the host answered; `nil` when the workspace was busy, with a notice.
    private func mergeGroupClaimed(_ facts: GroupMergeFacts, deleteAfter: Bool, dialog generation: Int) async
        -> GroupMergeAsk?
    {
        // Another run of Review owns `isRunning` until it ends.
        guard let project, !isRunning else { return nil }
        guard let claims = claim(facts) else {
            closeDialog()
            notice = Self.busyNotice(facts.workspace, "not merged")
            return nil
        }
        isRunning = true
        defer {
            isRunning = false
            for claim in claims { claim.store.finishingByUser.remove(claim.key) }
        }
        groupConflicts[Self.key(facts.workspace)] = nil
        let delete = UUID()
        guard let group = facts.group ?? project.workspaceGroup(of: facts.workspace) else {
            return GroupMergeAsk(done: GroupMergeDone(refusal: "\(facts.workspace.name) is gone."), delete: delete)
        }
        return await ask(facts, group: group, deleteAfter: deleteAfter, delete: delete, dialog: generation)
    }

    /// Takes the workspace and every project's worktree of `facts` for its merge.
    ///
    /// - Returns: What was taken; `nil` when one was taken already.
    private func claim(_ facts: GroupMergeFacts) -> [(store: ProjectStore, key: String)]? {
        guard let project else { return nil }
        var claims: [(store: ProjectStore, key: String)] = []
        // An agent's merge has read no projects yet: every project's worktree is taken.
        let projects =
            facts.projects.isEmpty
            ? project.groupMembers(of: facts.workspace).map { ($0.store, $0.worktree) }
            : facts.projects.map { ($0.store, $0.worktree) }
        let wanted =
            [(project, PathKey.normalized(facts.workspace.path))]
            + projects.map { ($0.0, PathKey.normalized($0.1.path)) }
        for (store, key) in wanted where !claims.contains(where: { $0.store === store && $0.key == key }) {
            guard store.finishingByUser.insert(key).inserted else {
                for claim in claims { claim.store.finishingByUser.remove(claim.key) }
                return nil
            }
            claims.append((store, key))
        }
        return claims
    }

    /// Asks this Mac's host for the merge of `facts` the Merge dialog shown as `generation` confirmed, the Delete after
    /// it named `delete`.
    private func ask(
        _ facts: GroupMergeFacts,
        group: WorkspaceGroup,
        deleteAfter: Bool,
        delete: UUID,
        dialog generation: Int
    ) async -> GroupMergeAsk {
        guard let app = project?.app else { return GroupMergeAsk(lost: .offline, delete: delete) }
        let request: GroupMergeRequest
        do {
            request = try await groupMergeRequest(of: facts.workspace, group: group, caller: "")
        } catch {
            return GroupMergeAsk(done: GroupMergeDone(refusal: ErrorText.of(error)), delete: delete)
        }
        if deleteAfter { askDeleteAfter(delete, of: facts.workspace, group: group) }
        // Closing the dialog from here on stops the merge up to right before git.
        let id = UUID()
        let params = GroupMergeParams(
            request: request,
            way: facts.way,
            title: facts.title,
            deleteAfter: deleteAfter,
            delete: delete,
            confirmed: facts.read,
            id: id
        )
        mergingInHost = (dialog: generation, id: id)
        defer { if mergingInHost?.id == id { mergingInHost = nil } }
        do {
            return GroupMergeAsk(
                done: try await app.hostDeletes(of: project).groupMerge(params, undo: app.trash.undo),
                delete: delete
            )
        } catch {
            return GroupMergeAsk(lost: error, delete: delete)
        }
    }

    // MARK: - After the merge

    /// Tells how a merge of several repositories ended, shows a conflict in its dialog, marks what went in, shows the
    /// carry of the root's synced files and the Delete after it.
    ///
    /// - Parameters:
    ///   - facts: What the merge was asked by: the dialog's facts, or for an agent the workspace alone.
    ///   - asked: What the host answered.
    ///   - deleteAfter: True when a Delete after the merge was asked for.
    ///   - caller: The asking agent's pane; `nil` for the dialog.
    ///   - generation: The Merge dialog that asked, which closes once git ran; `nil` for an agent.
    /// - Returns: The result with the Delete's outcome.
    @discardableResult
    func finishGroupMerge(
        _ facts: GroupMergeFacts,
        asked: GroupMergeAsk,
        deleteAfter: Bool,
        caller: String?,
        dialog generation: Int? = nil
    ) async -> GroupMergeResult {
        guard let project else { return GroupMergeResult(workspace: facts.workspace.name) }
        let workspace = facts.workspace
        guard let done = asked.done else {
            return await lostGroupMerge(facts, asked.lost ?? .outcomeUnknown, delete: deleteAfter ? asked.delete : nil)
        }
        if deleteAfter, !done.isMerged { forget(asked.delete) }
        var facts = facts
        if let read = done.facts, let group = facts.group ?? project.workspaceGroup(of: workspace) {
            let title = facts.title
            let way = facts.way
            facts = groupMergeFacts(read, of: workspace, group: group)
            facts.title = title
            facts.way = way
        }
        var result = GroupMergeResult(
            workspace: workspace.name,
            projects: done.projects,
            leftOut: done.leftOut,
            refusal: done.refusal
        )
        // An agent's merge its own read refused tells only the agent, as before it ran.
        if caller != nil, done.projects.isEmpty, done.refusal != nil { return result }
        // Past the first phase the dialog's merge closes it, while still shown: git ran.
        if let generation, done.refusal == nil { closeDialog(ifStill: generation) }
        if result.isMerged {
            let delete = deleteAfter ? asked.delete : nil
            await showMerged(facts, done: done, delete: delete, caller: caller, result: &result)
        } else if let conflicted = result.conflicted,
            case .conflicted(let files, let withUncommitted) = conflicted.state,
            let member = facts.projects.first(where: { $0.name == conflicted.project })
        {
            showConflict(
                of: member,
                files: files,
                withUncommitted: withUncommitted,
                in: facts,
                result: result,
                caller: caller
            )
        } else {
            let wentIn = result.projects.contains { $0.state == .putBack || $0.isKept }
            notice = .groupFinished(
                GroupFinishReport(
                    title: wentIn ? "Merge stopped, projects put back" : "Nothing merged",
                    workspace: workspace.path,
                    projects: result.projects,
                    retry: .merge,
                    reason: result.refusal
                )
            )
        }
        for store in Self.stores(of: facts, root: project) { await store.refreshGit() }
        if target === workspace { reload() }
        return result
    }

    /// Marks what went in, shows the carry of the root's synced files and the Delete after the merge, and tells it.
    private func showMerged(
        _ facts: GroupMergeFacts,
        done: GroupMergeDone,
        delete: UUID?,
        caller: String?,
        result: inout GroupMergeResult
    ) async {
        guard let project else { return }
        let workspace = facts.workspace
        let key = Self.key(workspace)
        for end in facts.projects {
            let commit = result.projects.first { $0.project == end.name }?.commit
            end.worktree.markMerged(tip: end.tip, commit: commit)
        }
        project.noteMergedInBacklog(
            workspace,
            commit: result.projects.lazy.compactMap(\.commit).first,
            wholeGroup: true
        )
        mergedGroups[key] = facts.projects.map { "\($0.name) → \($0.into.branch)" }.joined(separator: ", ")
        groupConflicts[key] = nil
        if let carried = done.carried {
            project.showCarry(
                carried.carry,
                of: workspace.path,
                name: workspace.name,
                base: carried.base,
                byUser: false
            )
        } else if let reason = done.notCarried {
            project.notice = .failure(title: "Synced files of \(workspace.name) not carried", detail: reason)
        }
        var report = GroupFinishReport(
            title: "Merged \(workspace.name)",
            workspace: workspace.path,
            projects: result.projects
        )
        if let delete, let group = facts.group ?? project.workspaceGroup(of: workspace) {
            await takeGroupDelete(
                done.deleted,
                id: delete,
                of: workspace,
                group: group,
                caller: caller,
                result: &result,
                report: &report
            )
        }
        notice = .groupFinished(report)
    }

    /// Shows "Can't merge cleanly" for the project whose conflict stopped the merge, and the notice of what stayed in
    /// when a project could not be put back.
    private func showConflict(  // swiftlint:disable:this function_parameter_count
        of member: GroupFinishProject,
        files: [ConflictFile],
        withUncommitted: Bool,
        in facts: GroupMergeFacts,
        result: GroupMergeResult,
        caller: String?
    ) {
        let workspace = facts.workspace
        var shown = ConflictFacts(
            workspace: member.worktree,
            branch: member.branch,
            target: member.into.branch,
            files: files,
            withUncommittedChanges: withUncommitted,
            folder: member.into.folder
        )
        shown.message = Self.mergeMessage(of: member, title: facts.title).text
        shown.way = facts.way
        shown.project = member.name
        shown.group = workspace
        shown.putBack = result.projects.filter { $0.state == .putBack }.map(\.project)
        shown.notMerged = result.projects.filter { $0.state == .notReached }.map(\.project)
        groupConflicts[Self.key(workspace)] = shown
        if caller == nil { show(.conflict(shown)) }
        if result.projects.contains(where: \.isKept) {
            notice = .groupFinished(
                GroupFinishReport(
                    title: "Merge stopped in \(member.name)",
                    workspace: workspace.path,
                    projects: result.projects,
                    retry: .merge
                )
            )
        }
    }

    /// The merge commit's message of one project: `title` as its subject when an agent gave one.
    private static func mergeMessage(of member: GroupFinishProject, title: String?) -> ChildMergeMessage {
        guard let title else {
            return ChildMergeMessage(branch: member.branch, target: member.into.branch, commits: member.commits)
        }
        return ChildMergeMessage(branch: member.branch, target: member.into.branch, subject: title)
    }

    /// Shows a merge this Mac's host did not answer: one whose outcome is unknown may have gone in, and its Delete
    /// after it may have run; one that never reached the host merged nothing.
    private func lostGroupMerge(_ facts: GroupMergeFacts, _ error: HostError, delete: UUID?) async -> GroupMergeResult {
        let workspace = facts.workspace
        var result = GroupMergeResult(workspace: workspace.name)
        if let delete { _ = await failedInHost(delete, error, name: workspace.name) }
        if error == .outcomeUnknown {
            result.unknown = true
            // The Delete's notice says the workspace may be deleted, which says more.
            if delete == nil {
                notice = .failure(
                    title: "\(workspace.name) may be merged",
                    detail: HostError.outcomeUnknown.sentence
                )
            }
        } else {
            result.refusal = ErrorText.of(error)
            notice = .failure(title: "Merge failed", detail: ErrorText.of(error))
        }
        if let project {
            for store in Self.stores(of: facts, root: project) { await store.refreshGit() }
        }
        return result
    }

    /// Follows the Delete `id` after the merge of `workspace` of several repositories until the host answers: the window
    /// runs it as the dialog's Delete, for an agent's merge too, as the merge went in.
    private func askDeleteAfter(_ id: UUID, of workspace: WorkspaceModel, group: WorkspaceGroup) {
        askedInHost.insert(id)
        deletingInHost[id] = DeletingInHost(workspace: workspace, group: group, byUser: true)
    }

    /// Shows the Delete this Mac's host ran after a merge that went in whole: the removal with Undo, why the workspace
    /// stays, or that the asking agent's own goes once its turn ends.
    private func takeGroupDelete(  // swiftlint:disable:this function_parameter_count
        _ deleted: GroupDeleteDone?,
        id: UUID,
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        caller: String?,
        result: inout GroupMergeResult,
        report: inout GroupFinishReport
    ) async {
        guard let deleted else { return forget(id) }
        let retired = answered(id)
        switch deleted.outcome {
        case .deferred:
            // Its end comes under no id, at the end of the turn.
            askedInHost.remove(id)
            if let caller {
                // What the window knew at the ask: the host asks before the folders go once the turn is over.
                deferredInHost[caller] = DeferredInHost(
                    workspace: workspace,
                    tabs: Set(project?.tabs(for: workspace).map(\.id) ?? []),
                    target: "",
                    group: group,
                    merged: true
                )
            }
            result.deletesAfterTurn = true
        case .kept(let refusal):
            if let retired, let app = project?.app {
                await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders)
            }
            result.kept = refusal.reason
            report.kept = refusal.reason
        case .removed(let removal):
            notice = nil
            await show(removal, of: workspace, group: group, retired: retired?.folders)
            var undo: DeleteUndo?
            var kept: String?
            switch notice {
            case .deleted(_, _, _, _, let shown)?: undo = shown
            case .failure(_, let detail)?: kept = detail
            default: kept = isCurrent(workspace) ? "It stayed." : nil
            }
            notice = nil
            result.deleted = undo != nil || !isCurrent(workspace)
            result.kept = kept
            report.deleted = result.deleted
            report.kept = kept
            report.undo = undo
        }
    }

    /// The root's store and every project's store of `facts`, each once.
    private static func stores(of facts: GroupMergeFacts, root: ProjectStore) -> [ProjectStore] {
        var stores = [root]
        for member in facts.projects where !stores.contains(where: { $0 === member.store }) {
            stores.append(member.store)
        }
        return stores
    }

    // MARK: - Conflicts by project

    /// The conflict that stopped the last Merge of the workspace `workspace` of several repositories, while
    /// nothing merged since; the footer names its project.
    package func groupConflict(of workspace: WorkspaceModel) -> ConflictFacts? {
        groupConflicts[Self.key(workspace)]
    }

    /// The conflict Review shows for the workspace `workspace` of several repositories: the last Merge's,
    /// while no merge or rebase stopped in one of its projects since and it still has commits to merge.
    package func shownGroupConflict(of workspace: WorkspaceModel) -> ConflictFacts? {
        groupMergeBlock(of: workspace) == nil ? groupConflict(of: workspace) : nil
    }

    /// Shows "Can't merge cleanly" again for the conflict the footer names.
    package func showGroupConflict(of workspace: WorkspaceModel) {
        guard let conflict = groupConflict(of: workspace) else { return }
        show(.conflict(conflict))
    }

    /// The review of the project of a conflict of a workspace of several repositories whose worktree is not
    /// the folder's own, shown in this window; `nil` for the folder's own and for a workspace of one.
    func memberReview(of facts: ConflictFacts) -> ReviewStore? {
        guard facts.group != nil, let project, !project.copies.contains(where: { $0 === facts.workspace }) else {
            return nil
        }
        guard let store = project.members.first(where: { $0.copies.contains { $0 === facts.workspace } }) else {
            return nil
        }
        return center?.presentedStore(for: store)
    }

    /// The workspace of several repositories `workspace` is a project of, with the review of the folder; `nil`
    /// for a workspace of one.
    func groupHolding(_ workspace: WorkspaceModel) -> (review: ReviewStore, group: WorkspaceModel)? {
        guard let project else { return nil }
        let root = project.owner ?? project
        let group =
            project.owner == nil
            ? (project.workspaceGroup(of: workspace) != nil ? workspace : nil)
            : root.groupWorkspace(withMemberAt: workspace.path)
        guard let group, let review = center?.store(for: root) else { return nil }
        return (review, group)
    }

    /// The merge or rebase stopped in a project of the reviewed workspace of several repositories, with the
    /// project's name and worktree; `nil` when none is.
    package var stoppedInTargetProject: StoppedProject? {
        guard let target, isGroup(target), let project else { return nil }
        for member in project.groupMembers(of: target) {
            if let stopped = member.worktree.stoppedOperation {
                return StoppedProject(name: member.place.name, worktree: member.worktree, operation: stopped)
            }
        }
        return nil
    }

    /// Resolve… of the bar over a workspace of several repositories: Conflicts of the project where the merge
    /// or rebase stopped.
    package func openTargetProjectConflicts() async {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else { return }
        await review.openConflicts(of: stopped.worktree)
    }

    /// What Abort of the bar over a workspace of several repositories asks first, `nil` when it asks nothing.
    package func targetProjectAbortQuestion() async -> ConflictsQuestion? {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else {
            return nil
        }
        return await review.stoppedAbortQuestion(of: stopped.worktree)
    }

    /// Abort of the bar over a workspace of several repositories: undoes `operation` in its project.
    package func abortTargetProject(operation: GitOperation) async {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else { return }
        await review.abortStopped(stopped.worktree, operation: operation)
    }

    /// The review of the store that lists `worktree`: this one for the folder's own, a member's otherwise.
    private func review(ofWorktree worktree: WorkspaceModel) -> ReviewStore? {
        guard let project else { return nil }
        if project.copies.contains(where: { $0 === worktree }) { return self }
        guard let store = project.members.first(where: { $0.copies.contains { $0 === worktree } }) else { return nil }
        return center?.presentedStore(for: store)
    }

    // MARK: - Agent

    /// Has this Mac's host merge the workspace `workspace` of several repositories for an agent's `merge_workspace` as
    /// Merge in Review does: every project with commits into its own target, a child's into its parent's projects, all
    /// of them or none.
    ///
    /// The host decides and words the answer. The window holds the workspace and every project's worktree while it
    /// runs, tells the host what only it knows (``groupMergeRequest(of:group:caller:)``) and shows what the host did
    /// with the notices of a Merge in Review.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row in the folder's project.
    ///   - deleteAfter: True when the call asks for the Delete after the merge.
    ///   - title: The call's title, which a conflict Review keeps for Resolve shows; `nil` keeps each project's default.
    ///   - caller: The id of the calling agent's pane.
    ///   - ask: How the host is asked.
    /// - Returns: What the agent reads.
    func mergeGroupForAgent(
        _ workspace: WorkspaceModel,
        deleteAfter: Bool,
        title: String?,
        caller: String,
        ask: HostChangeAsk
    ) async -> MCPToolResult {
        let name = project?.toolName(of: workspace) ?? workspace.name
        guard let project, let app = project.app, let group = project.workspaceGroup(of: workspace) else {
            let result = GroupMergeResult(workspace: name, refusal: AgentDelete.gone(name))
            return MCPToolResult(text: result.answer(undo: TrashKeeper.undoWindow), isError: true)
        }
        // This Mac's host reads the projects and checks them all again before git.
        var facts = GroupMergeFacts(
            workspace: workspace,
            branch: group.branch,
            projects: [],
            leftOut: [],
            refusal: nil,
            unsentNotes: 0
        )
        facts.group = group
        facts.title = title
        var change = WorkspaceChangeFacts(workspace: PathKey.normalized(workspace.path))
        let claims = isRunning ? nil : claim(facts)
        if claims != nil {
            isRunning = true
        } else {
            change.hold = isRunning ? .reviewBusy : .beingFinished
        }
        defer {
            if let claims {
                isRunning = false
                for claim in claims { claim.store.finishingByUser.remove(claim.key) }
            }
        }
        let delete = UUID()
        if claims != nil {
            groupConflicts[Self.key(workspace)] = nil
            change = await told(change, of: workspace, group: group, caller: caller, id: delete)
            if deleteAfter, change.merge != nil { askDeleteAfter(delete, of: workspace, group: group) }
        }
        let answer: AgentToolAnswer
        do throws(HostError) {
            // The host reads the Review dialogs open now, not those the window told before the user closed one.
            await app.agentPlacements.sent()
            answer = try await ask(change)
        } catch {
            let asked = deleteAfter && change.merge != nil
            var result = await lostGroupMerge(facts, error, delete: asked ? delete : nil)
            result.workspace = name
            return MCPToolResult(text: result.answer(undo: TrashKeeper.undoWindow), isError: true)
        }
        guard case .groupMerged(let done)? = answer.change else {
            // Nothing ran under the id: no end of it comes.
            if deleteAfter { forget(delete) }
            return answer.result
        }
        if change.hold == .beingFinished, done.projects.isEmpty, done.refusal == AgentDelete.beingFinished {
            notice = Self.busyNotice(workspace, "not merged")
        }
        let asked = GroupMergeAsk(done: done, delete: delete)
        await finishGroupMerge(facts, asked: asked, deleteAfter: deleteAfter, caller: caller)
        return answer.result
    }

    /// The Merge the window asks for once it holds `workspace` of several repositories: Review's facts, with the Delete
    /// after it under `id`; why it keeps the workspace when it cannot tell them.
    private func told(
        _ change: WorkspaceChangeFacts,
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        caller: String,
        id: UUID
    ) async -> WorkspaceChangeFacts {
        var change = change
        let request: GroupMergeRequest
        do {
            request = try await groupMergeRequest(of: workspace, group: group, caller: caller)
        } catch {
            change.hold = .kept(ErrorText.of(error))
            return change
        }
        guard let app = project?.app else {
            change.hold = .kept(AgentDelete.gone(workspace.name))
            return change
        }
        let undo = HostWorkspaceDeletes.seconds(of: app.trash.undo)
        change.merge = WorkspaceChangeFacts.Merge(request: .group(request), delete: id, undoSeconds: undo)
        return change
    }
}

/// A merge or rebase stopped in a project of a workspace of several repositories.
package struct StoppedProject {
    /// The project's name: `web`.
    package var name: String
    /// The project's worktree in the workspace.
    package var worktree: WorkspaceModel
    package var operation: GitOperation
}
