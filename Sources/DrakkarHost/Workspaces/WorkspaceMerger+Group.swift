import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Merge of a workspace of several repositories: each project with commits into its own target, all of them or
// none. The first phase reads every project and its target again and asks git's trial merge in each; a conflict
// anywhere stops it before anything changes. The second merges project by project, the targets' uncommitted changes
// held in the stash until every project is in. Should one fail after others went in, those go back where they were,
// each only when nothing moved it since; then the changes come back.
extension WorkspaceMerger {
    /// One project of a workspace of several repositories, with what reads it.
    struct GroupPart: Sendable {
        /// The project's name: `web`.
        var name: String
        var member: WorkspaceGroup.Member
        var layout: WorktreeLayout
        var preferences: ProjectPreferences
    }

    /// The sentence of a failure of git or the disk in a merge of a workspace of several repositories, as the window
    /// words it: no client words a project's end again.
    static func groupFailure(_ error: any Error) -> String {
        switch error {
        case let gitError as GitError: gitError.sentence
        case WorktreeError.git(let gitError): gitError.sentence
        default: failure(error).reason
        }
    }

    /// The text of a merge of a workspace of several repositories its dialog stopped before git.
    static let groupStoppedByAsker = "The dialog closed."

    /// The projects of `group` in the order the client shows them; one it does not name comes after them, named by its
    /// folder.
    ///
    /// - Parameters:
    ///   - group: The workspace's record.
    ///   - request: What the client told.
    ///   - layouts: Where each project's workspaces live, as the host knows it, by normalized project path.
    /// - Returns: The projects, or why the host cannot read one.
    static func groupParts(
        of group: WorkspaceGroup,
        request: GroupMergeRequest,
        layouts: [String: WorktreeLayout]
    ) -> Result<[GroupPart], DeleteRefusal> {
        let order = request.projects.map { PathKey.normalized($0.project) }
        var parts: [(index: Int, part: GroupPart)] = []
        for member in group.members {
            let key = PathKey.normalized(member.project)
            let told = request.delete.told.member(of: member.project)
            let name = member.project.standardizedFileURL.lastPathComponent
            guard let layout = told?.layout ?? layouts[key] else {
                return .failure(DeleteRefusal(reason: "Drakkar's host does not know where \(name)'s workspaces are."))
            }
            let part = GroupPart(
                name: request.projects.first { PathKey.normalized($0.project) == key }?.name ?? name,
                member: member,
                layout: layout,
                preferences: told?.preferences ?? ProjectPreferences(root: member.project)
            )
            parts.append((order.firstIndex(of: key) ?? order.count, part))
        }
        // Stable: the projects the client does not name keep the record's order.
        return .success(
            parts.enumerated().sorted { ($0.element.index, $0.offset) < ($1.element.index, $1.offset) }
                .map(\.element.part)
        )
    }

    // MARK: - Facts

    /// Reads what the Merge dialog of a workspace of several repositories shows: each project with commits, where it
    /// goes, and why Merge does not run.
    ///
    /// A project git no longer lists is left out, as one without a branch or commits is, named.
    ///
    /// - Throws: git's error.
    func groupRead(_ request: GroupMergeRequest, group: WorkspaceGroup, parts: [GroupPart]) async throws
        -> GroupMergeDialogFacts
    {
        var refusal: String?
        var projects: [GroupMergeProject] = []
        var leftOut: [String] = []
        for part in parts {
            let folder = part.member.worktree
            let into: MergeTarget
            do {
                into = try await deleter.destination(of: Self.deleteRequest(of: part), names: request.names).target
            } catch RemovalReadError.notListed {
                continue
            }
            let status = try await git.status(in: folder)
            let stopped = try await git.operationInProgress(in: folder, status: status)
            if refusal == nil, let stopped { refusal = Self.stoppedIn(stopped, project: part.name) }
            guard let branch = status.branch ?? stopped.flatMap({ $0.isRebase ? $0.branch : nil }) else {
                leftOut.append(part.name)
                continue
            }
            let commits = try await git.log(LogQuery(scope: .revisions(["\(into.branch)..\(branch)"])), in: folder)
            guard !commits.isEmpty else {
                leftOut.append(part.name)
                continue
            }
            let project = GroupMergeProject(
                name: part.name,
                project: part.member.project,
                folder: folder,
                branch: branch,
                into: into,
                commits: commits,
                tip: status.head,
                uncommittedInTarget: try await uncommittedInTarget(into, of: part)
            )
            projects.append(project)
            if refusal == nil { refusal = try await targetRefusal(of: project) }
        }
        if refusal == nil, projects.isEmpty { refusal = "No project has commits to merge" }
        return GroupMergeDialogFacts(branch: group.branch, projects: projects, leftOut: leftOut, refusal: refusal)
    }

    /// The Delete of one project's worktree, which reads where its work goes.
    static func deleteRequest(of part: GroupPart) -> WorkspaceDeleteRequest {
        let name = part.member.worktree.lastPathComponent
        let told = DeleteTold(
            name: name,
            toolName: name,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: part.preferences,
            branchChoice: .ifMerged
        )
        return WorkspaceDeleteRequest(
            project: part.member.project,
            layout: part.layout,
            workspace: part.member.worktree,
            caller: "",
            told: told
        )
    }

    /// `Finish or abort the merge of main in web first` for a merge or rebase stopped in a project's worktree.
    static func stoppedIn(_ operation: GitOperation, project: String) -> String {
        switch operation.kind {
        case .merge: "Finish or abort the merge of \(operation.incoming) in \(project) first"
        case .rebase: "Finish or abort the rebase onto \(operation.incoming) in \(project) first"
        case .cherryPick: "Finish or abort the cherry-pick of \(operation.incoming) in \(project) first"
        }
    }

    /// Uncommitted files of the folder a project's merge goes into, the worktrees and repositories nested in it, such
    /// as the other projects of the folder of several, left out; none for a merge without a folder.
    private func uncommittedInTarget(_ into: MergeTarget, of part: GroupPart) async throws -> Int {
        guard into.checkout == .inFolder else { return 0 }
        let inventory = try await deleter.inventory.inventory(
            of: part.member.project,
            inRepositoryFolder: part.layout.inRepositoryFolder,
            drakkarRoot: part.layout.root
        )
        let status = try await git.status(in: into.folder).excluding(
            nested: Self.nested(in: inventory, of: into.folder)
        )
        let repositories = status.changes.filter { change in
            change.kind == .untracked
                && NestedRepositories.holdsRepository(
                    into.folder.appending(path: change.path, directoryHint: .isDirectory)
                )
        }
        return status.excluding(nested: repositories.map(\.path)).changes.count
    }

    /// Why a project's merge cannot run, naming the project; `nil` when it can.
    ///
    /// A base checked out in another folder, a merge or rebase stopped where it goes, and a parent workspace with
    /// uncommitted changes, which its agent may be writing, refuse it.
    private func targetRefusal(of project: GroupMergeProject) async throws -> String? {
        let name = project.name
        if case .elsewhere(let place) = project.into.checkout {
            return "\(name): " + MergeRefusal.checkedOutElsewhere(branch: project.into.branch, place: place).reason
        }
        guard project.into.checkout == .inFolder else { return nil }
        if let stopped = try await git.operationInProgress(in: project.into.folder, status: nil) {
            let what = stopped.kind.noun
            return "\(project.into.branch) in \(name) is in the middle of a \(what) — finish or abort it first"
        }
        if project.into.isParent, project.uncommittedInTarget > 0 {
            return "The parent workspace has uncommitted changes in \(name) — commit them first"
        }
        return nil
    }

    // MARK: - Run

    /// The merge of a workspace of several repositories, with what it read and who asked.
    struct GroupRun: Sendable {
        var params: GroupMergeParams
        var group: WorkspaceGroup
        var parts: [GroupPart]
        var facts: GroupMergeDialogFacts
        var agents: Agents
        /// The records of the machine's workspaces of several repositories: a child's base is its parent's folder
        /// while that is kept.
        var records: [WorkspaceGroup]
        /// True once the asker stopped the merge.
        var isStopped: @Sendable () -> Bool

        var request: GroupMergeRequest { params.request }
        /// The pane whose working is the call itself: an agent's; the user's merge counts every agent.
        var besides: String? { request.byUser ? nil : request.caller }

        func part(of project: GroupMergeProject) -> GroupPart? {
            parts.first { PathKey.normalized($0.member.project) == PathKey.normalized(project.project) }
        }
    }

    /// One project merged in the second phase: what undoes it should a later project fail.
    private struct GroupMerged {
        var project: GroupMergeProject
        /// The commit the merge commit was made on, its first parent, where undoing it moves the target back; `nil`
        /// when the merge made no commit, the branch being in already.
        var previous: String?
        /// The commit the merge made the target.
        var head: String
        /// The stash the target's uncommitted changes wait in until every project is in.
        var stash: String?
    }

    /// How the second phase ended for one project.
    private enum GroupStep {
        case merged(GroupMerged)
        /// It stopped there, as told.
        case failed(GroupProjectEnd)

        static func failed(_ project: GroupMergeProject, _ state: GroupProjectEnd.State) -> GroupStep {
            .failed(GroupProjectEnd(project: project.name, target: project.into.branch, state: state))
        }
    }

    /// Checks every project, then merges them one by one; undoes what went in when one fails.
    ///
    /// - Returns: How each project ended; carried root files of a merge that went in whole, for a root without git.
    func runGroup(_ run: GroupRun) async -> GroupMergeDone {
        var done = GroupMergeDone(leftOut: run.facts.leftOut, facts: run.facts)
        if let refusal = await checkGroup(run) {
            done.refusal = refusal.reason
            done.projects = refusal.ends
            done.byAsker = refusal.byAsker
            return done
        }
        // The last moment the asker's stop is taken: from here on every project goes or goes back.
        if run.isStopped() {
            done.refusal = Self.groupStoppedByAsker
            done.byAsker = true
            done.projects = run.facts.projects.map {
                GroupProjectEnd(project: $0.name, target: $0.into.branch, state: .notReached)
            }
            return done
        }
        var merged: [GroupMerged] = []
        for (index, project) in run.facts.projects.enumerated() {
            switch await mergeOne(project, of: run) {
            case .merged(let one):
                merged.append(one)
            case .failed(let failed):
                done.projects = await putBack(merged)
                done.projects.append(failed)
                done.projects += run.facts.projects.dropFirst(index + 1).map {
                    GroupProjectEnd(project: $0.name, target: $0.into.branch, state: .notReached)
                }
                return done
            }
        }
        done.projects = await restoreAll(merged)
        guard done.isMerged else { return done }
        switch await carryRootAgentFiles(of: run) {
        case .carried(let carried): done.carried = carried
        case .failed(let reason): done.notCarried = reason
        case nil: break
        }
        return done
    }

    /// Why the first phase stopped the merge before git changed anything.
    private struct GroupRefusal {
        var reason: String
        /// The project that stopped it and the others, not reached.
        var ends: [GroupProjectEnd]
        /// True when its asker stopped it.
        var byAsker = false
    }

    /// The first phase: reads every project and its target again and asks git's trial merge in each.
    ///
    /// - Returns: Why nothing may merge, naming the project; `nil` when every project merges cleanly.
    private func checkGroup(_ run: GroupRun) async -> GroupRefusal? {
        let projects = run.facts.projects
        let untouched = { (stopper: GroupMergeProject, state: GroupProjectEnd.State) -> [GroupProjectEnd] in
            projects.map { other in
                GroupProjectEnd(
                    project: other.name,
                    target: other.into.branch,
                    state: other.project == stopper.project ? state : .notReached
                )
            }
        }
        for project in projects {
            if run.isStopped() {
                let reason = Self.groupStoppedByAsker
                return GroupRefusal(reason: reason, ends: untouched(project, .failed(reason)), byAsker: true)
            }
            let stop: String?
            do {
                stop = try await changedSinceRead(project, of: run)
            } catch {
                let detail = Self.groupFailure(error)
                return GroupRefusal(reason: "\(project.name): " + detail, ends: untouched(project, .failed(detail)))
            }
            if let stop { return GroupRefusal(reason: stop, ends: untouched(project, .failed(stop))) }
            let check: MergeTreeResult
            do {
                check = try await git.checkMerge(
                    project.tip ?? project.branch,
                    into: project.into.revision,
                    in: project.into.folder
                )
            } catch {
                let detail = Self.groupFailure(error)
                return GroupRefusal(reason: "\(project.name): \(detail)", ends: untouched(project, .failed(detail)))
            }
            if !check.isClean {
                let files = await conflictFiles(
                    check.conflictedPaths,
                    branch: project.tip ?? project.branch,
                    into: project.into.revision,
                    counted: true,
                    in: project.into.folder
                )
                let state = GroupProjectEnd.State.conflicted(files, withUncommittedChanges: false)
                return GroupRefusal(reason: "Conflict in \(project.name)", ends: untouched(project, state))
            }
        }
        return nil
    }

    /// Reads a project and its target again right before the merge.
    ///
    /// - Returns: Why it may not merge now, naming the project; `nil` when it is as read.
    /// - Throws: git's error.
    private func changedSinceRead(_ project: GroupMergeProject, of run: GroupRun) async throws -> String? {
        guard let part = run.part(of: project) else { return "\(project.name) is no longer in the workspace." }
        let status = try await git.status(in: project.folder)
        // A branch checked out nowhere has no folder to read: the merge moves it only from its tip.
        let inFolder = project.into.checkout == .inFolder
        let target = inFolder ? try await git.status(in: project.into.folder) : nil
        var operation: GitOperation?
        if let target { operation = try await git.operationInProgress(in: project.into.folder, status: target) }
        let uncommitted = inFolder ? try await uncommittedInTarget(project.into, of: part) : 0
        let link = try await agentLinkRefusal(
            merging: project.tip ?? project.branch,
            into: project.into.branch,
            project: project.project,
            preferences: part.preferences,
            in: project.folder
        )
        let now = try await deleter.destination(of: Self.deleteRequest(of: part), names: run.request.names).target
        let moved = status.head != project.tip || status.branch != project.branch
        let switched = target.map { $0.branch != project.into.branch } ?? false
        if moved || switched || now != project.into {
            let subject = "\(project.into.branch) or \(project.branch) in \(project.name)"
            return Self.changedMeanwhile(subject, byUser: run.request.byUser)
        }
        if let operation {
            let what = operation.kind.noun
            return "\(project.into.branch) in \(project.name) is in the middle of a \(what) — finish or abort it first"
        }
        if project.into.isParent, uncommitted > 0 {
            return "The parent workspace has uncommitted changes in \(project.name) — commit them first"
        }
        if let busy = await mainAgentRefusal(project, uncommitted: uncommitted, of: run) { return busy }
        if let link { return "\(project.name): \(link.reason)" }
        return nil
    }

    /// Why a project's merge into the main checkout may not put that folder's `uncommitted` changes into the stash now,
    /// naming the project; `nil` when it may.
    ///
    /// The stash holds them until every project is in, gone from the folder all that while: an agent other than the
    /// asker working in the folder of several would write over them. Unlike a merge of one project, the changes go
    /// aside even when the merge meets none of them, as undoing a merge needs a folder without uncommitted changes.
    private func mainAgentRefusal(_ project: GroupMergeProject, uncommitted: Int, of run: GroupRun) async -> String? {
        guard project.into.isMainCheckout, uncommitted > 0,
            !(await run.agents.busy([PathKey.normalized(run.group.root)], run.besides)).isEmpty
        else { return nil }
        return "\(project.into.branch) in \(project.name) has uncommitted changes and an agent working there — "
            + "the merge would put them aside under it until every project is in. Try again when it stops"
    }

    /// Merges one project in the second phase, by a merge commit or a squash as the merge asks.
    ///
    /// Git merges with the target's uncommitted changes held in the stash; a parent workspace's stay where they are. A
    /// base checked out nowhere is merged without a folder. What undoes the merge is the first parent of the commit it
    /// made, read after it: a commit the target took between a read before and the merge would go with the undo. An
    /// agent other than the asker that started working in the folder of several since the first phase stops it, and
    /// the projects before it go back.
    private func mergeOne(_ project: GroupMergeProject, of run: GroupRun) async -> GroupStep {
        let into = project.into
        let incoming = project.tip ?? project.branch
        let before: String
        let outcome: MergeOutcome
        do {
            let strategy = groupStrategy(of: project, in: run)
            if into.checkout == .nowhere {
                guard let tip = try await git.revision(into.revision, in: into.folder) else {
                    throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(into.branch) is gone")
                }
                before = tip
                outcome = try await git.mergeWithoutCheckout(
                    incoming,
                    into: into.branch,
                    at: tip,
                    strategy: strategy,
                    in: into.folder
                )
            } else {
                guard let head = try await git.status(in: into.folder).head else { throw GitError.noCommits }
                before = head
                // Re-read right before git: the earlier projects took a while.
                if into.isMainCheckout, let part = run.part(of: project) {
                    let uncommitted = try await uncommittedInTarget(into, of: part)
                    if let busy = await mainAgentRefusal(project, uncommitted: uncommitted, of: run) {
                        return .failed(project, .failed(busy))
                    }
                }
                outcome = try await git.merge(
                    incoming,
                    named: project.branch,
                    strategy: strategy,
                    uncommitted: into.isParent ? .leftInPlace : .stashedUntilRestored,
                    in: into.folder
                )
            }
        } catch {
            return .failed(project, .failed(Self.groupFailure(error)))
        }
        switch outcome {
        case .conflicted(let paths, let withUncommitted):
            let files = await conflictFiles(
                paths,
                branch: incoming,
                into: into.revision,
                counted: !withUncommitted,
                in: into.folder
            )
            return .failed(project, .conflicted(files, withUncommittedChanges: withUncommitted))
        case .merged(let head, let uncommitted):
            var done = GroupMerged(project: project, previous: nil, head: head, stash: nil)
            if case .setAside(let commit) = uncommitted { done.stash = commit }
            do {
                done.previous = try await madeOn(head, before: before, merging: incoming, way: run.params.way, in: into)
            } catch {
                // In, with nothing known to undo it by: it stays, and the projects before it go back.
                var end = GroupProjectEnd(
                    project: project.name,
                    target: into.branch,
                    state: .kept(Self.groupFailure(error))
                )
                end.stash = await restore(done)
                return .failed(end)
            }
            return .merged(done)
        }
    }

    /// The commit the merge of `incoming` made `head` on, its first parent; `nil` when the merge made no commit, `head`
    /// being the target as it was before (`before`).
    ///
    /// A merge commit has `incoming` as its second parent; a squash commit has no second parent at all.
    private func madeOn(
        _ head: String,
        before: String,
        merging incoming: String,
        way: MergeWay,
        in into: MergeTarget
    ) async throws -> String? {
        guard head != before else { return nil }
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

    /// Moves the targets of the projects merged so far back where they were, last merged first, each only when nothing
    /// moved it since; then puts their uncommitted changes back.
    ///
    /// - Returns: How each project ended, in merge order.
    private func putBack(_ merged: [GroupMerged]) async -> [GroupProjectEnd] {
        var ends: [GroupProjectEnd] = []
        for done in merged.reversed() {
            let project = done.project
            var state = GroupProjectEnd.State.putBack
            do {
                // A merge that made no commit left the target where it was.
                if let previous = done.previous {
                    switch try await git.undoMerge(
                        into: project.into.branch,
                        merged: done.head,
                        previous: previous,
                        in: project.into.folder
                    ) {
                    case .undone: state = .putBack
                    case .kept(let reason): state = .kept(GroupMergeKept.sentence(reason, target: project.into.branch))
                    }
                }
            } catch {
                state = .kept(Self.groupFailure(error))
            }
            var end = GroupProjectEnd(project: project.name, target: project.into.branch, state: state)
            end.stash = await restore(done)
            ends.insert(end, at: 0)
        }
        return ends
    }

    /// Puts back the uncommitted changes of every target once every project went in.
    ///
    /// - Returns: Each project merged, with the stash its changes stay in when they could not come back.
    private func restoreAll(_ merged: [GroupMerged]) async -> [GroupProjectEnd] {
        var ends: [GroupProjectEnd] = []
        for done in merged {
            let project = done.project
            var end = GroupProjectEnd(
                project: project.name,
                target: project.into.branch,
                state: .merged(commits: project.commits.count)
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
        guard let stash = done.stash else { return nil }
        do {
            let restored = try await git.restoreUncommitted(stash, in: done.project.into.folder)
            if case .keptInStash(let commit) = restored { return commit }
            return nil
        } catch {
            deleter.log.error("Restoring a target's changes failed", detail: String(describing: error))
            return stash
        }
    }

    /// How one project merges: a merge commit titled as the asker says, or a squash commit titled after the session.
    private func groupStrategy(of project: GroupMergeProject, in run: GroupRun) -> MergeStrategy {
        guard run.params.way == .squash else {
            return .mergeCommit(message: Self.groupMergeMessage(of: project, title: run.params.title).text)
        }
        let squash = ChildMergeMessage.squash(
            title: run.request.sessionTitle,
            commits: project.commits,
            branch: project.branch
        )
        return .squash(message: ChildMergeMessage.appendingTask(run.group.task, to: squash))
    }

    /// The merge commit's message of one project: `title` as its subject when an agent gave one.
    static func groupMergeMessage(of project: GroupMergeProject, title: String?) -> ChildMergeMessage {
        guard let title else {
            return ChildMergeMessage(branch: project.branch, target: project.into.branch, commits: project.commits)
        }
        return ChildMergeMessage(branch: project.branch, target: project.into.branch, subject: title)
    }

    // MARK: - After the merge

    /// Carries the synced files of the folder of a workspace of several repositories back once its projects merged.
    ///
    /// Only for a root without git: its folder keeps them as copies, which no merge of git's carries. A root that is a
    /// repository has its own worktree there, carried as any.
    ///
    /// - Returns: What the carry did; `nil` when it did not run.
    private func carryRootAgentFiles(of run: GroupRun) async -> GroupCarry? {
        let group = run.group
        guard !run.request.delete.told.rootIsRepository, !NestedRepositories.holdsRepository(group.folder),
            await agentFiles.record(of: group.folder) != nil
        else { return nil }
        let base = await groupAgentFilesBase(of: group, records: run.records)
        do throws(AgentFilesError) {
            let carry = try await agentFiles.carry(.toBase, copy: group.folder, base: base)
            return .carried(CarriedAgentFiles(carry: carry, base: base.folder))
        } catch {
            return .failed(ErrorText.of(error))
        }
    }

    /// Where the synced files of the folder of a workspace of several repositories whose root has no git go back: the
    /// parent workspace's folder while its record is kept, else the root's, as the window's rule has it.
    private func groupAgentFilesBase(of group: WorkspaceGroup, records: [WorkspaceGroup]) async -> AgentFilesBase {
        let parent = group.parent
        let kept = records.contains { record in
            parent.map { PathKey.normalized(record.folder) == PathKey.normalized($0) } ?? false
        }
        let facts = MergeTargetFacts(
            root: group.root,
            mainBranch: nil,
            mainWorkingBranch: nil,
            parent: kept ? parent.map { MergeTargetFacts.Parent(folder: $0, workingBranch: nil) } : nil,
            recordedBase: nil,
            localBranches: nil
        )
        var gone: URL?
        if !kept, let parent, !(await deleter.trash.offersUndo(of: parent)) { gone = parent }
        return MergeTarget.of(facts) { _ in nil }.agentFilesBase(replacing: gone)
    }
}

/// What the carry of the root's synced files after a Merge of a workspace of several repositories did.
enum GroupCarry: Sendable {
    case carried(CarriedAgentFiles)
    /// It failed, for this reason (``AgentFilesError/explanation``).
    case failed(String)
}
