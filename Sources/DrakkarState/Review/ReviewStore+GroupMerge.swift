import DrakkarModel
import DrakkarServices
import Foundation

/// A project of a workspace of several repositories with the store that reads its repository and its
/// worktree as that store lists it.
struct GroupMember {
    var place: CopyProject
    var store: ProjectStore
    var worktree: WorkspaceModel
}

/// Who runs a Merge of a workspace of several repositories: its dialog, or an agent.
enum GroupAsker {
    /// The Merge dialog shown as `generation`.
    case dialog(generation: Int)
    /// An agent through `merge_workspace`; `caller` is its pane.
    case agent(caller: String)

    /// The pane of the agent that asked, whose own working is the call itself; `nil` for the dialog.
    var caller: String? {
        guard case .agent(let caller) = self else { return nil }
        return caller
    }
}

/// One project merged in the second phase: what undoes it should a later project fail.
private struct GroupMerged {
    var project: GroupFinishProject
    /// The commit the merge commit was made on, its first parent, where undoing it moves the target back;
    /// `nil` when the merge made no commit, the branch being in already.
    var previous: String?
    /// The commit the merge made the target.
    var head: String
    /// The stash the target's uncommitted changes wait in until every project is in.
    var stash: String?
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

/// Merge of a workspace of a folder of several repositories: each project with commits into its own target,
/// all of them or none.
///
/// The first phase checks every project and asks git's trial merge in each; a conflict anywhere stops it
/// before anything changes. The second merges project by project, the targets' uncommitted changes held in
/// the stash until every project is in. Should one fail after others went in, those go back where they
/// were, each only when nothing moved it since; then the changes come back.
extension ReviewStore {
    /// True when `workspace` is a workspace of a folder of several repositories: it merges, pushes and opens
    /// pull requests project by project.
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

    /// How many projects Merge and Push and create PRs of the reviewed workspace of several repositories
    /// name, as ``GroupFinishCount`` counts them.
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
            notice = .failure(title: "Merge not started", detail: ProjectStore.message(of: error))
        }
    }

    /// Reads what a Merge of the workspace `workspace` of several repositories goes by.
    ///
    /// - Returns: The facts; `nil` when `workspace` is no such workspace.
    /// - Throws: Git's error.
    func groupMergeFacts(of workspace: WorkspaceModel) async throws -> GroupMergeFacts? {
        guard let project, let group = project.workspaceGroup(of: workspace) else { return nil }
        await notesReady()
        var facts = GroupMergeFacts(
            workspace: workspace,
            branch: group.branch,
            projects: [],
            leftOut: [],
            refusal: nil,
            unsentNotes: notes(of: workspace).count
        )
        for member in project.groupMembers(of: workspace) {
            if facts.refusal == nil, let stopped = member.worktree.stoppedOperation {
                facts.refusal = FinishBlock.stoppedIn(stopped, project: member.place.name).reason
            }
            guard let read = try await finishProject(member) else {
                facts.leftOut.append(member.place.name)
                continue
            }
            guard !read.commits.isEmpty else {
                facts.leftOut.append(member.place.name)
                continue
            }
            facts.projects.append(read)
            if facts.refusal == nil { facts.refusal = targetRefusal(of: read) }
        }
        if facts.refusal == nil, facts.projects.isEmpty { facts.refusal = "No project has commits to merge" }
        return facts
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

    /// Why a project's merge cannot run, naming the project; `nil` when it can.
    ///
    /// A base checked out in another folder, a merge or rebase stopped where it goes, and a parent workspace
    /// with uncommitted changes, which its agent may be writing, refuse it.
    private func targetRefusal(of project: GroupFinishProject) -> String? {
        let name = project.name
        if let refused = Self.elsewhereRefusal(of: project) { return refused }
        guard project.into.checkout == .inFolder else { return nil }
        let holder = project.into.isParent ? project.store.workspace(at: project.into.folder) : project.store.main
        if let stopped = holder?.stoppedOperation {
            let what = stopped.isMerge ? "merge" : "rebase"
            return "\(project.into.branch) in \(name) is in the middle of a \(what) — finish or abort it first"
        }
        if project.into.isParent, project.uncommittedInTarget > 0 {
            return "The parent workspace has uncommitted changes in \(name) — commit them first"
        }
        return nil
    }

    /// `web: develop is checked out in ws-2` for a project whose base is checked out in another folder;
    /// `nil` for any other.
    private static func elsewhereRefusal(of project: GroupFinishProject) -> String? {
        guard case .elsewhere(let place) = project.into.checkout else { return nil }
        return "\(project.name): " + MergeRefusal.checkedOutElsewhere(branch: project.into.branch, place: place).reason
    }

    /// Merges the workspace of the open Merge dialog of several repositories, all of its projects with
    /// commits or none; deletes it afterwards when asked and nothing would be lost.
    ///
    /// - Parameters:
    ///   - way: A merge commit or a squash in every project; a rebase is refused, as a rebased branch cannot
    ///     be put back should a later project fail.
    ///   - deleteAfter: Deletes the workspace and its branches after a merge that went in whole.
    package func runGroupMerge(_ way: MergeWay = .mergeCommit, deleteAfter: Bool) async {
        guard case .groupMerge(var facts) = dialog, !isRunning, facts.refusal == nil, way != .rebase else { return }
        facts.way = way
        let generation = dialogGeneration
        let result = await mergeGroupClaimed(facts, asker: .dialog(generation: generation))
        guard let result else { return }
        await finishGroupMerge(facts, result: result, deleteAfter: deleteAfter, caller: nil)
    }

    /// Runs the merge of `facts` with the workspace and every project's worktree taken for it.
    ///
    /// - Returns: How it ended; `nil` when the workspace was busy, with a notice.
    private func mergeGroupClaimed(_ facts: GroupMergeFacts, asker: GroupAsker) async -> GroupMergeResult? {
        // Another run of Review owns `isRunning` until it ends.
        guard let project, !isRunning else { return nil }
        var claims: [(store: ProjectStore, key: String)] = []
        let wanted =
            [(project, PathKey.normalized(facts.workspace.path))]
            + facts.projects.map { ($0.store, PathKey.normalized($0.worktree.path)) }
        for (store, key) in wanted where !claims.contains(where: { $0.store === store && $0.key == key }) {
            guard store.finishingByUser.insert(key).inserted else {
                for claim in claims { claim.store.finishingByUser.remove(claim.key) }
                if case .dialog = asker { closeDialog() }
                notice = Self.busyNotice(facts.workspace, "not merged")
                return nil
            }
            claims.append((store, key))
        }
        isRunning = true
        defer {
            isRunning = false
            for claim in claims { claim.store.finishingByUser.remove(claim.key) }
        }
        groupConflicts[Self.key(facts.workspace)] = nil
        return await mergeGroup(facts, asker: asker)
    }

    /// Checks every project, then merges them one by one; undoes what went in when one fails.
    private func mergeGroup(_ facts: GroupMergeFacts, asker: GroupAsker) async -> GroupMergeResult {
        var result = GroupMergeResult(workspace: facts.workspace.name, leftOut: facts.leftOut)
        if let refusal = await checkGroup(facts, asker: asker) {
            result.refusal = refusal.reason
            result.projects = refusal.ends
            return result
        }
        if case .dialog(let generation) = asker { closeDialog(ifStill: generation) }
        var merged: [GroupMerged] = []
        for (index, project) in facts.projects.enumerated() {
            switch await mergeOne(project, of: facts, caller: asker.caller) {
            case .merged(let done):
                merged.append(done)
            case .failed(let failed):
                result.projects = await putBack(merged)
                result.projects.append(failed)
                result.projects += facts.projects.dropFirst(index + 1).map {
                    GroupProjectEnd(project: $0.name, target: $0.into.branch, state: .notReached)
                }
                return result
            }
        }
        result.projects = await restoreAll(merged)
        return result
    }

    /// Why the first phase stopped the merge before git changed anything.
    private struct GroupRefusal {
        var reason: String
        /// The project that stopped it and the others, not reached.
        var ends: [GroupProjectEnd]
    }

    /// The first phase: reads every project and its target again and asks git's trial merge in each.
    ///
    /// - Returns: Why nothing may merge, naming the project; `nil` when every project merges cleanly.
    private func checkGroup(_ facts: GroupMergeFacts, asker: GroupAsker) async -> GroupRefusal? {
        guard let project else { return GroupRefusal(reason: "The project closed.", ends: []) }
        let git = project.services.git
        let untouched = { (stopper: GroupFinishProject, state: GroupProjectEnd.State) -> [GroupProjectEnd] in
            facts.projects.map { other in
                GroupProjectEnd(
                    project: other.name,
                    target: other.into.branch,
                    state: other.place == stopper.place ? state : .notReached
                )
            }
        }
        for member in facts.projects {
            let stop: String?
            do {
                stop = try await changedSinceRead(member, asker: asker)
            } catch {
                return GroupRefusal(
                    reason: "\(member.name): " + ProjectStore.message(of: error),
                    ends: untouched(member, .failed(ProjectStore.message(of: error)))
                )
            }
            if let stop { return GroupRefusal(reason: stop, ends: untouched(member, .failed(stop))) }
            let check: MergeTreeResult
            do {
                check = try await git.checkMerge(
                    member.tip ?? member.branch,
                    into: member.into.revision,
                    in: member.into.folder
                )
            } catch {
                let detail = ProjectStore.message(of: error)
                return GroupRefusal(reason: "\(member.name): \(detail)", ends: untouched(member, .failed(detail)))
            }
            if !check.isClean {
                let files = await conflictFiles(
                    check.conflictedPaths,
                    branch: member.tip ?? member.branch,
                    into: member.into.revision,
                    counted: true,
                    in: member.into.folder
                )
                let state = GroupProjectEnd.State.conflicted(files, withUncommittedChanges: false)
                return GroupRefusal(reason: "Conflict in \(member.name)", ends: untouched(member, state))
            }
        }
        return nil
    }

    /// Reads a project and its target again right before the merge.
    ///
    /// - Returns: Why it may not merge now, naming the project; `nil` when it is as read.
    /// - Throws: Git's error.
    private func changedSinceRead(_ member: GroupFinishProject, asker: GroupAsker) async throws -> String? {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await git.status(in: member.place.folder)
        // A branch checked out nowhere has no folder to read: the merge moves it only from its tip.
        let inFolder = member.into.checkout == .inFolder
        let target = inFolder ? try await git.status(in: member.into.folder) : nil
        var operation: GitOperation?
        if let target { operation = try await git.operationInProgress(in: member.into.folder, status: target) }
        let uncommitted = inFolder ? try await uncommittedInTarget(member.into) : 0
        let link = try await agentLinkRefusal(
            merging: member.tip ?? member.branch,
            into: member.into.branch,
            in: member.place.folder,
            of: member.store
        )
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        if case .dialog(let generation) = asker, dialogGeneration != generation { return "The dialog closed." }
        let moved = status.head != member.tip || status.branch != member.branch
        let switched = target.map { $0.branch != member.into.branch } ?? false
        if moved || switched || member.store.mergeTarget(of: member.worktree) != member.into {
            let subject = "\(member.into.branch) or \(member.branch) in \(member.name)"
            if case .dialog = asker { return "\(subject) changed since the dialog opened. Open it again." }
            return "\(subject) changed while the merge started. Try again."
        }
        if let operation {
            let what = operation.isMerge ? "merge" : "rebase"
            return "\(member.into.branch) in \(member.name) is in the middle of a \(what) — finish or abort it first"
        }
        if member.into.isParent, uncommitted > 0 {
            return "The parent workspace has uncommitted changes in \(member.name) — commit them first"
        }
        if let busy = mainAgentRefusal(member, uncommitted: uncommitted, caller: asker.caller) { return busy }
        if let link { return "\(member.name): \(link.reason)" }
        return nil
    }

    /// Why a project's merge into the main checkout may not put that folder's `uncommitted` changes into the
    /// stash now, naming the project; `nil` when it may.
    ///
    /// The stash holds them until every project is in, gone from the folder all that while: an agent other
    /// than `caller` working there would write over them. Unlike a merge of one project, the changes go aside
    /// even when the merge meets none of them, as undoing a merge needs a folder without uncommitted changes.
    private func mainAgentRefusal(_ member: GroupFinishProject, uncommitted: Int, caller: String?) -> String? {
        guard let project, member.into.isMainCheckout, uncommitted > 0,
            hasWorkingAgent(in: project.main, besides: caller)
        else { return nil }
        return "\(member.into.branch) in \(member.name) has uncommitted changes and an agent working there — "
            + "the merge would put them aside under it until every project is in. Try again when it stops"
    }

    /// Merges one project of `facts` in the second phase, by a merge commit or a squash as `facts` says.
    ///
    /// Git merges with the target's uncommitted changes held in the stash; a parent workspace's stay where
    /// they are. A base checked out nowhere is merged without a folder. What undoes the merge is the first
    /// parent of the commit it made, read after it: a commit the target took between a read before and the
    /// merge would go with the undo. An agent other than `caller` that started working in the main checkout since
    /// the first phase stops it, and the projects before it go back.
    private func mergeOne(_ member: GroupFinishProject, of facts: GroupMergeFacts, caller: String?) async -> GroupStep {
        guard let project else {
            return .failed(member, .failed("The project closed."))
        }
        let git = project.services.git
        let into = member.into
        let before: String
        let outcome: MergeOutcome
        do {
            let strategy = strategy(of: member, in: facts)
            if into.checkout == .nowhere {
                guard let tip = try await git.revision(into.revision, in: into.folder) else {
                    throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(into.branch) is gone")
                }
                before = tip
                outcome = try await git.mergeWithoutCheckout(
                    member.tip ?? member.branch,
                    into: into.branch,
                    at: tip,
                    strategy: strategy,
                    in: into.folder
                )
            } else {
                guard let head = try await git.status(in: into.folder).head else { throw GitError.noCommits }
                before = head
                // Re-read right before git: the earlier projects took a while.
                let uncommitted = into.isMainCheckout ? try await uncommittedInTarget(into) : 0
                if let busy = mainAgentRefusal(member, uncommitted: uncommitted, caller: caller) {
                    return .failed(member, .failed(busy))
                }
                outcome = try await git.merge(
                    member.tip ?? member.branch,
                    named: member.branch,
                    strategy: strategy,
                    uncommitted: into.isParent ? .leftInPlace : .stashedUntilRestored,
                    in: into.folder
                )
            }
        } catch {
            return .failed(member, .failed(ProjectStore.message(of: error)))
        }
        switch outcome {
        case .conflicted(let paths, let withUncommitted):
            let files = await conflictFiles(
                paths,
                branch: member.tip ?? member.branch,
                into: into.revision,
                counted: !withUncommitted,
                in: into.folder
            )
            return .failed(member, .conflicted(files, withUncommittedChanges: withUncommitted))
        case .merged(let head, let uncommitted):
            var done = GroupMerged(project: member, previous: nil, head: head, stash: nil)
            if case .setAside(let commit) = uncommitted { done.stash = commit }
            do {
                done.previous = try await madeOn(
                    head,
                    before: before,
                    merging: member.tip ?? member.branch,
                    way: facts.way,
                    in: into
                )
            } catch {
                // In, with nothing known to undo it by: it stays, and the projects before it go back.
                var end = GroupProjectEnd(
                    project: member.name,
                    target: into.branch,
                    state: .kept(ProjectStore.message(of: error))
                )
                end.stash = await restore(done)
                return .failed(end)
            }
            return .merged(done)
        }
    }

    /// The commit the merge of `incoming` made `head` on, its first parent; `nil` when the merge made no
    /// commit, `head` being the target as it was before (`before`).
    ///
    /// A merge commit has `incoming` as its second parent; a squash commit has no second parent at all.
    private func madeOn(
        _ head: String,
        before: String,
        merging incoming: String,
        way: MergeWay,
        in into: MergeTarget
    ) async throws -> String? {
        guard head != before, let project else { return nil }
        let git = project.services.git
        let second = try await git.revision("\(head)^2", in: into.folder)
        if way == .squash {
            guard second == nil else { return nil }
        } else {
            guard let second, try await git.revision("\(incoming)^{commit}", in: into.folder) == second else {
                return nil
            }
        }
        return try await git.revision("\(head)^1", in: into.folder)
    }

    /// Moves the targets of the projects merged so far back where they were, last merged first, each only
    /// when nothing moved it since; then puts their uncommitted changes back.
    ///
    /// - Returns: How each project ended, in merge order.
    private func putBack(_ merged: [GroupMerged]) async -> [GroupProjectEnd] {
        var ends: [GroupProjectEnd] = []
        for done in merged.reversed() {
            let member = done.project
            var state = GroupProjectEnd.State.putBack
            do {
                // A merge that made no commit left the target where it was.
                if let previous = done.previous {
                    state = try await putBack(done, to: previous)
                }
            } catch {
                state = .kept(ProjectStore.message(of: error))
            }
            var end = GroupProjectEnd(project: member.name, target: member.into.branch, state: state)
            end.stash = await restore(done)
            ends.insert(end, at: 0)
        }
        return ends
    }

    /// Moves the target of `done` back to `previous` when nothing moved it since.
    ///
    /// - Returns: `putBack`, or why it stays merged.
    /// - Throws: Git's error.
    private func putBack(_ done: GroupMerged, to previous: String) async throws -> GroupProjectEnd.State {
        guard let project else { return .kept("The project closed.") }
        let into = done.project.into
        switch try await project.services.git.undoMerge(
            into: into.branch,
            merged: done.head,
            previous: previous,
            in: into.folder
        ) {
        case .undone: return .putBack
        case .kept(let reason): return .kept(Self.sentence(reason, target: into.branch))
        }
    }

    /// Puts back the uncommitted changes of every target once every project went in.
    ///
    /// - Returns: Each project merged, with the stash its changes stay in when they could not come back.
    private func restoreAll(_ merged: [GroupMerged]) async -> [GroupProjectEnd] {
        var ends: [GroupProjectEnd] = []
        for done in merged {
            let member = done.project
            var end = GroupProjectEnd(
                project: member.name,
                target: member.into.branch,
                state: .merged(commits: member.commits.count)
            )
            end.commit = done.head
            end.stash = await restore(done)
            ends.append(end)
        }
        return ends
    }

    /// Puts back the target's uncommitted changes the merge of `done` held in the stash.
    ///
    /// - Returns: The stash commit they stay in, `nil` when they came back or there were none.
    private func restore(_ done: GroupMerged) async -> String? {
        guard let stash = done.stash, let project else { return nil }
        do {
            let restored = try await project.services.git.restoreUncommitted(stash, in: done.project.into.folder)
            if case .keptInStash(let commit) = restored { return commit }
            return nil
        } catch {
            Self.log.error("Restoring a target's changes failed: \(String(describing: error), privacy: .private)")
            return stash
        }
    }

    /// How one project of `facts` merges: a merge commit, or a squash commit titled after the session.
    private func strategy(of member: GroupFinishProject, in facts: GroupMergeFacts) -> MergeStrategy {
        guard facts.way == .squash else {
            return .mergeCommit(message: Self.mergeMessage(of: member, title: facts.title).text)
        }
        let task = project?.workspaceGroup(of: facts.workspace)?.task
        let message = defaultSquashMessage(
            of: facts.workspace,
            commits: member.commits,
            branch: member.branch,
            task: task
        )
        return .squash(message: message)
    }

    /// The merge commit's message of one project: `title` as its subject when an agent gave one.
    private static func mergeMessage(of member: GroupFinishProject, title: String?) -> ChildMergeMessage {
        guard let title else {
            return ChildMergeMessage(branch: member.branch, target: member.into.branch, commits: member.commits)
        }
        return ChildMergeMessage(branch: member.branch, target: member.into.branch, subject: title)
    }

    /// Why a merged project stays merged: `main moved on`.
    private static func sentence(_ reason: MergeKeptReason, target: String) -> String {
        switch reason {
        case .moved(let head?): "\(target) moved on to \(head.prefix(7)) since"
        case .moved(nil): "\(target) is gone"
        case .uncommittedChanges(let paths): "\(target) has uncommitted changes: " + paths.joined(separator: ", ")
        case .checkedOutElsewhere(let folder): "\(target) is checked out in \(folder.lastPathComponent) now"
        case .notMadeOnPrevious: "\(target) took other commits right before the merge"
        }
    }

    // MARK: - After the merge

    /// Tells how a merge of several repositories ended, shows a conflict in its dialog, marks what went in,
    /// carries the root's agent files and deletes the workspace when asked.
    ///
    /// - Returns: The result with the Delete's outcome.
    @discardableResult
    func finishGroupMerge(
        _ facts: GroupMergeFacts,
        result: GroupMergeResult,
        deleteAfter: Bool,
        caller: String?
    ) async -> GroupMergeResult {
        guard let project else { return result }
        var result = result
        let workspace = facts.workspace
        let key = Self.key(workspace)
        if result.isMerged {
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
            await carryGroupRootAgentFiles(of: workspace)
            var report = GroupFinishReport(
                title: "Merged \(workspace.name)",
                workspace: workspace.path,
                projects: result.projects
            )
            if deleteAfter { await deleteAfterGroupMerge(workspace, caller: caller, result: &result, report: &report) }
            notice = .groupFinished(report)
        } else if let conflicted = result.conflicted,
            case .conflicted(let files, let withUncommitted) = conflicted.state,
            let member = facts.projects.first(where: { $0.name == conflicted.project })
        {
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
            groupConflicts[key] = shown
            if caller == nil { show(.conflict(shown)) }
            if result.projects.contains(where: { if case .kept = $0.state { true } else { false } }) {
                notice = .groupFinished(
                    GroupFinishReport(
                        title: "Merge stopped in \(member.name)",
                        workspace: workspace.path,
                        projects: result.projects,
                        retry: .merge
                    )
                )
            }
        } else {
            let wentIn = result.projects.contains { $0.state == .putBack || Self.isKept($0.state) }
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

    private static func isKept(_ state: GroupProjectEnd.State) -> Bool {
        if case .kept = state { return true }
        return false
    }

    /// The root's store and every project's store of `facts`, each once.
    private static func stores(of facts: GroupMergeFacts, root: ProjectStore) -> [ProjectStore] {
        var stores = [root]
        for member in facts.projects where !stores.contains(where: { $0 === member.store }) {
            stores.append(member.store)
        }
        return stores
    }

    /// Carries the agent files of the workspace `workspace` of several repositories back into its root once
    /// its projects merged.
    ///
    /// The root without git keeps them as copies in the folder, which no merge of git's carries; a root that
    /// is a repository has its own worktree there, carried as any.
    func carryGroupRootAgentFiles(of workspace: WorkspaceModel) async {
        guard let project else { return }
        let dotGit = workspace.path.appending(path: ".git", directoryHint: .notDirectory)
        // A folder git holds carries with its own worktree; unknown without a connection, so nothing goes.
        guard (try? await project.services.files.kind(of: dotGit)) == .some(nil),
            await project.services.agentFiles.record(of: workspace.path) != nil
        else { return }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return }
        await project.carryAgentFiles(of: workspace, .toBase, byUser: false)
    }

    /// The Delete asked for with a merge that went in: now, or for the caller's own once its turn ends, as
    /// deleting it now would end the call.
    private func deleteAfterGroupMerge(
        _ workspace: WorkspaceModel,
        caller: String?,
        result: inout GroupMergeResult,
        report: inout GroupFinishReport
    ) async {
        if let caller, isOwn(workspace, caller: caller) {
            // This Mac's host checks it now and again once the turn is over, then deletes it.
            switch await deferGroupInHost(workspace, caller: caller) {
            case .deferred:
                result.deletesAfterTurn = true
            case .refused(let reason):
                result.kept = reason
                report.kept = reason
            case .unknown:
                // The host may delete it at the end of the turn: the notice of the Delete says it may be deleted.
                result.kept = HostErrorText.sentence(.outcomeUnknown)
                report.kept = result.kept
            }
            return
        }
        let deleted = await deleteGroupAfterMerge(workspace)
        result.deleted = deleted.undo != nil || !isCurrent(workspace)
        result.kept = deleted.kept
        report.deleted = result.deleted
        report.kept = deleted.kept
        report.undo = deleted.undo
    }

    /// Deletes a merged workspace of several repositories when nothing would be lost and no one asks.
    ///
    /// - Returns: The Undo of the Delete when it went, why the workspace stayed otherwise.
    private func deleteGroupAfterMerge(_ workspace: WorkspaceModel) async -> (undo: DeleteUndo?, kept: String?) {
        let facts: GroupDeleteFacts
        do {
            guard let read = try await groupDeleteFacts(of: workspace) else { return (nil, nil) }
            facts = read
        } catch {
            return (nil, ProjectStore.message(of: error))
        }
        switch facts.outcome(for: facts.defaultChoice) {
        case .ready: break
        case .blocked(let reason): return (nil, reason)
        case .needsConfirmation:
            return (nil, "It holds work Delete would ask about. Delete it from Review.")
        }
        await runGroupDelete(facts, choice: facts.defaultChoice)
        switch notice {
        case .deleted(_, _, _, _, let undo)?:
            notice = nil
            return (undo, nil)
        case .failure(_, let detail)?:
            notice = nil
            return (nil, detail)
        default:
            return (nil, isCurrent(workspace) ? "It stayed." : nil)
        }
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

    /// Merges the workspace `workspace` of several repositories for an agent's `merge_workspace`, as Merge
    /// in Review does: every project with commits into its own target, a child's into its parent's projects,
    /// all of them or none.
    ///
    /// No dialog opens: the notices say what happened. A workspace with a working agent other than the
    /// caller, or a dialog of Review open on it, is not merged.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row in the folder's project.
    ///   - deleteAfter: Deletes it afterwards when nothing would be lost; the caller's own once its turn ends.
    ///   - title: What the branch did, the subject of every merge commit; `nil` keeps each project's default.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, by project.
    package func mergeGroupForAgent(
        _ workspace: WorkspaceModel,
        deleteAfter: Bool,
        title: String? = nil,
        caller: String
    ) async -> GroupMergeResult {
        var refused = GroupMergeResult(workspace: project?.toolName(of: workspace) ?? workspace.name)
        guard isGroup(workspace) else {
            refused.refusal = "\(workspace.name) is not a workspace of several projects."
            return refused
        }
        if let refusal = agentGroupMergeRefusal(of: workspace, caller: caller) {
            refused.refusal = refusal
            return refused
        }
        var facts: GroupMergeFacts
        do {
            guard let read = try await groupMergeFacts(of: workspace) else { return refused }
            facts = read
        } catch {
            refused.refusal = ProjectStore.message(of: error)
            return refused
        }
        if let refusal = facts.refusal {
            refused.refusal = refusal
            refused.leftOut = facts.leftOut
            return refused
        }
        // Re-check after await: a dialog, an agent or another run of Review may have started meanwhile.
        guard isCurrent(workspace) else {
            refused.refusal = "\(workspace.name) is gone."
            return refused
        }
        if let refusal = agentGroupMergeRefusal(of: workspace, caller: caller) {
            refused.refusal = refusal
            return refused
        }
        facts.title = title
        guard let result = await mergeGroupClaimed(facts, asker: .agent(caller: caller)) else {
            refused.refusal = "It is being merged or removed right now. Try again when that is done."
            return refused
        }
        var answered = await finishGroupMerge(facts, result: result, deleteAfter: deleteAfter, caller: caller)
        answered.workspace = refused.workspace
        // An agent's workspace goes once merged and idle (``ProjectStore/scheduleMergeChecks(after:)``).
        answered.deletesByItself =
            !deleteAfter && workspace.createdBy == .agent && answered.isMerged && !answered.deleted
            && project?.groupMembers(of: workspace).contains { $0.worktree.cameBackFromTrash } != true
        return answered
    }

    /// Why `merge_workspace` leaves the workspace `workspace` of several repositories alone now, `nil` when
    /// it may merge: a dialog of Review open on it, an agent other than the caller's at work in it, or
    /// another merge, push or delete of Review running.
    private func agentGroupMergeRefusal(of workspace: WorkspaceModel, caller: String) -> String? {
        if dialog != nil, dialogWorkspace === workspace { return "\(workspace.name) is open in a dialog of Review." }
        let busy = busyAgents(in: workspace, besides: caller)
        if !busy.isEmpty { return Self.busyRefusal(of: workspace, statuses: busy.map(\.displayStatus)) }
        guard !isRunning else {
            return "Review is running another merge, push or delete. Try again when it is done."
        }
        return nil
    }

    /// The workspace the open dialog is about, `nil` without one.
    private var dialogWorkspace: WorkspaceModel? {
        switch dialog {
        case .groupMerge(let facts): facts.workspace
        case .groupPullRequest(let facts): facts.workspace
        case .conflict(let facts): facts.group ?? facts.workspace
        default: nil
        }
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

/// How the second phase ended for one project.
private enum GroupStep {
    case merged(GroupMerged)
    /// It stopped there, as told.
    case failed(GroupProjectEnd)

    static func failed(_ project: GroupFinishProject, _ state: GroupProjectEnd.State) -> GroupStep {
        .failed(GroupProjectEnd(project: project.name, target: project.into.branch, state: state))
    }
}
