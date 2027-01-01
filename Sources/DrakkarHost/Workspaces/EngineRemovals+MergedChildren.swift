import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the engine keeps of its checks of the agents' merged children.
struct MergedChildChecks {
    /// A worktree the checks remember: a workspace made later in the folder of a removed one is another worktree.
    struct Worktree: Hashable {
        /// The normalized path.
        var path: String
        /// The id of its marker, or of its workspace of several repositories.
        var id: UUID?
    }

    /// The worktrees a check saw ahead of where they merge: a fast-forward merge of one is its own work.
    var seenAhead: Set<Worktree> = []
    /// When the engine last checked each project by itself on its layout, by normalized path: a layout comes with every
    /// read of the list.
    var laidOut: [String: Date] = [:]
    /// The projects whose children the engine checks soon by itself, by normalized path.
    var pending: [String: URL] = [:]
    /// The tip at which the backlog last noted each merged child this run: a check that finds it merged at the same
    /// tip again notes nothing, so a task the user took up again there stays until the host starts anew.
    var notedMerged: [Worktree: String] = [:]
    /// The engine's own pass over `pending`, while one runs.
    var running: Task<Void, Never>?
    /// Lets one check run at a time: a second of the same child waits and finds it gone.
    let gate = TurnGate()

    /// How long a project's layout does not start another check of its children.
    static let layoutEvery: TimeInterval = 5 * 60

    /// The most worktrees ``seenAhead`` keeps; past it, it starts over.
    static let seenAheadLimit = 1024
}

// An agent's child workspace whose branch is wholly in its parent's goes by itself, as Delete would, with Undo. A
// client asks for the check of the children its refreshes and its agents' turns touch, telling what only it knows —
// whether its tabs there hold only idle agents —, and shows what the engine found; when no client follows a project's
// list, the engine checks its children by itself once an agent there ends its turn, a Merge went in or the project is
// laid out, from its own facts. Before the folders go it asks the clients to retire their tabs, as any
// Delete.
extension EngineRemovals {
    /// How long the engine's own check waits after what started it: the turn's end settles, as for a deferred Delete.
    static let mergedChildrenSettle = Duration.seconds(1)

    /// Checks the children `request` names, in its order, and removes each that may go.
    func mergedChildren(_ request: MergedChildrenRequest, on engine: isolated some RemovalsEngine) async
        -> MergedChildrenAnswer
    {
        await mergeChecks.gate.run {
            await engine.isolated { await $0.removals.checkMergedChildren(request, on: $0) }
        }
    }

    private func checkMergedChildren(_ request: MergedChildrenRequest, on engine: isolated some RemovalsEngine) async
        -> MergedChildrenAnswer
    {
        var answer = MergedChildrenAnswer()
        for child in request.children {
            let found: MergedChildrenAnswer
            if let group = child.group {
                found = await checkMergedGroup(child, request: group, on: engine)
            } else {
                found = await checkMergedChild(child, of: request, on: engine)
            }
            answer.merged += found.merged
            answer.ahead.merge(found.ahead) { _, new in new }
        }
        return answer
    }

    /// Checks one agent's child of one repository and removes it when it may go.
    private func checkMergedChild(
        _ child: MergedChildTold,
        of request: MergedChildrenRequest,
        on engine: isolated some RemovalsEngine
    ) async -> MergedChildrenAnswer {
        var answer = MergedChildrenAnswer()
        let key = PathKey.normalized(child.workspace)
        // A Merge or Delete of it under way leaves it to that.
        guard !isClaimed(key), let layout = request.layout,
            let entry = await listedEntry(child.workspace, of: request.project, layout: layout, on: engine),
            entry.marker?.createdBy == .agent, entry.kind.isWorkspace, entry.marker?.groupID == nil,
            !entry.worktree.isPrunable, let branch = entry.worktree.branch
        else { return answer }
        let worktree = MergedChildChecks.Worktree(path: key, id: entry.marker?.id)
        let delete = WorkspaceDeleteRequest(
            project: request.project,
            layout: layout,
            workspace: child.workspace,
            caller: "",
            told: child.told
        )
        let found = await engine.deleter.checkMerged(
            delete,
            branch: branch,
            markerBranch: entry.marker?.branch,
            seenAhead: wasSeenAhead(worktree, by: child)
        )
        noteAhead(found.ahead, of: worktree, in: &answer)
        // A branch without commits of its own holds nothing to merge: a child whose agent has not committed yet, or one
        // only synced with its parent or renamed.
        guard let merged = found.merged, found.ownWork else { return answer }
        answer.merged.append(MergedChild(worktree: child.workspace, tip: merged.head, commit: merged.mergeCommit))
        if noteMerged(worktree, at: merged.head) {
            await engine.noteMergedInBacklog(
                project: request.project,
                workspace: child.workspace,
                into: merged.destination.target,
                commit: merged.mergeCommit
            )
        }
        // Once the user brought it back from the trash, it stays.
        guard merged.isClean, merged.isOwnBranch, child.idle, entry.marker?.cameBackFromTrash != true else {
            return answer
        }
        if let kept = await removeMerged(merged, on: engine) {
            answer.merged[answer.merged.count - 1].notCarried = kept
        }
        return answer
    }

    /// Remembers that the backlog notes `worktree` merged at `tip`.
    ///
    /// - Returns: False when it noted that already.
    private func noteMerged(_ worktree: MergedChildChecks.Worktree, at tip: String) -> Bool {
        guard mergeChecks.notedMerged[worktree] != tip else { return false }
        if mergeChecks.notedMerged.count >= MergedChildChecks.seenAheadLimit { mergeChecks.notedMerged = [:] }
        mergeChecks.notedMerged[worktree] = tip
        return true
    }

    /// Removes a merged child that passed every check, as Delete does: everything is read again first, and work, a
    /// busy folder, agent-file edits no carry took, an agent at work or a dialog about it keeps it.
    ///
    /// - Returns: The agent-file edits that kept it; `nil` when it went or something else kept it.
    private func removeMerged(_ merged: WorkspaceDeleter.MergedRead, on engine: isolated some RemovalsEngine) async
        -> LostAgentFiles?
    {
        let request = merged.request
        let key = PathKey.normalized(request.workspace)
        guard dialog(at: key) == nil, engine.busyStatuses(in: [key], besides: nil).isEmpty, claimRemoval(of: key)
        else {
            return nil
        }
        defer { releaseRemoval(of: key) }
        let target = merged.destination.target
        let agents = engine.deleteAgents()
        let deleter = engine.deleter
        let tabs = await deleter.tabFolders(of: request, agents: agents)
        guard let checked = await deleter.mergedRemoval(merged, tabs: tabs) else { return nil }
        var carried: CarriedAgentFiles?
        // Its merged agent files go to where it merges before the folder does.
        if let edits = await deleter.agentFilesHold(merged, carried: &carried) {
            if carried != nil {
                tellMergedEnd(of: request, .kept(DeleteRefusal(reason: "")), carried, into: target, on: engine)
            }
            return LostAgentFiles(
                worktree: request.workspace,
                name: request.told.name,
                isTarget: true,
                edits: edits,
                base: request.told.agentFilesBaseName ?? target.name
            )
        }
        let ran = await deleter.removeMerged(checked, of: merged, agents: agents, carried: &carried) { folders, batch in
            let retiring = DeleteRetiring(
                id: UUID(),
                project: request.project,
                workspace: request.workspace,
                name: request.told.name,
                caller: "",
                folders: folders,
                batch: batch,
                mergedInto: target
            )
            return await engine.isolated { await $0.removals.mayGo(retiring, name: request.told.name, on: $0) }
        }
        tellMergedEnd(of: request, ran.outcome, carried, into: target, notRestored: ran.notRestored, on: engine)
        return nil
    }

    /// Asks the clients before the folders of a merged child go, which keep it unless their tabs there hold only idle
    /// agents.
    ///
    /// With no client, what the engine places there decides.
    ///
    /// - Returns: Why the child `name` stays, `nil` when it goes.
    private func mayGo(_ retiring: DeleteRetiring, name: String, on engine: isolated some RemovalsEngine) async
        -> DeleteRefusal?
    {
        let keys = Set(retiring.folders.map(PathKey.normalized))
        if engine.subscribers(of: .workspaces).isEmpty {
            return engine.onlyIdleAgentsPlaced(in: keys) ? nil : DeleteRefusal(.notOnlyIdleAgents, of: name)
        }
        if let kept = await askToRetire(retiring, on: engine) { return kept }
        // Re-check after await: a dialog may have opened about it, or an agent another client holds started there, while
        // the clients answered.
        if !engine.busyStatuses(in: keys, besides: nil).isEmpty { return DeleteRefusal(.agentWorking, of: name) }
        return dialog(at: PathKey.normalized(retiring.workspace)).map { DeleteRefusal(.openDialog($0), of: name) }
    }

    // MARK: - Workspaces of several repositories

    /// Checks an agent's workspace of several repositories whole and removes it by an agent's Delete when every project
    /// is merged, clean and on its own branch: one project's worktree removed alone would leave it without that project.
    private func checkMergedGroup(
        _ child: MergedChildTold,
        request: GroupDeleteRequest,
        on engine: isolated some RemovalsEngine
    ) async -> MergedChildrenAnswer {
        var answer = MergedChildrenAnswer()
        // Only an agent's workspace goes by itself, as its record and each project's marker say.
        guard !isClaimed(PathKey.normalized(child.workspace)),
            let delete = await groupDelete(of: request, on: engine),
            delete.group.createdBy == .agent
        else { return answer }
        var reads: [WorkspaceDeleter.MergedRead] = []
        var ownWork = false
        var cameBack = false
        // A project not listed now is unknown: nothing is decided without it.
        for member in delete.group.members {
            let project = PathKey.normalized(member.project)
            let told = request.told.members.first { PathKey.normalized($0.project) == project }
            guard let layout = told?.layout ?? delete.layouts[project],
                let entry = await listedEntry(member.worktree, of: member.project, layout: layout, on: engine),
                entry.marker?.groupID == delete.group.id, !entry.worktree.isPrunable, let branch = entry.worktree.branch
            else { return answer }
            let worktree = MergedChildChecks.Worktree(
                path: PathKey.normalized(member.worktree),
                id: entry.marker?.id
            )
            let deleteMember = WorkspaceDeleteRequest(
                project: member.project,
                layout: layout,
                workspace: member.worktree,
                caller: "",
                told: DeleteTold(
                    name: child.told.name,
                    toolName: told?.toolName ?? child.told.toolName,
                    mergedTip: nil,
                    agentFilesBaseName: nil,
                    preferences: told?.preferences ?? ProjectPreferences(root: member.project),
                    branchChoice: request.told.branchChoice,
                    tabFolders: told?.tabFolders
                )
            )
            let found = await engine.deleter.checkMerged(
                deleteMember,
                branch: branch,
                markerBranch: entry.marker?.branch,
                seenAhead: wasSeenAhead(worktree, by: child)
            )
            noteAhead(found.ahead, of: worktree, in: &answer)
            guard let merged = found.merged else { return answer }
            reads.append(merged)
            ownWork = ownWork || found.ownWork
            cameBack = cameBack || entry.marker?.cameBackFromTrash == true
        }
        // A project without commits of its own is in its target from the start; one with them decides.
        guard ownWork, let first = reads.first else { return answer }
        answer.merged += reads.map {
            MergedChild(worktree: $0.request.workspace, tip: $0.head, commit: $0.mergeCommit, group: child.workspace)
        }
        let group = MergedChildChecks.Worktree(path: PathKey.normalized(child.workspace), id: delete.group.id)
        if noteMerged(group, at: reads.map(\.head).joined(separator: " ")) {
            await engine.noteMergedInBacklog(of: delete.group, commit: first.mergeCommit)
        }
        guard reads.allSatisfy({ $0.isClean && $0.isOwnBranch }), !cameBack, child.idle else { return answer }
        await removeMergedGroup(delete, request: request, reads: reads, into: first.destination.target, on: engine)
        return answer
    }

    /// Removes a merged workspace of several repositories by an agent's Delete: every project read again, and work, a
    /// setup, anything Delete would ask about or a project's synced files without a record that differ from its
    /// target's keep it.
    private func removeMergedGroup(
        _ delete: WorkspaceDeleter.GroupDelete,
        request: GroupDeleteRequest,
        reads: [WorkspaceDeleter.MergedRead],
        into: MergeTarget,
        on engine: isolated some RemovalsEngine
    )
        async
    {
        let group = delete.group
        let folder = PathKey.normalized(group.folder)
        guard dialog(at: folder) == nil, engine.busyStatuses(in: Self.folders(of: group), besides: nil).isEmpty,
            claimGroupRemoval(of: folder, on: engine) == nil
        else { return }
        defer { releaseRemoval(of: folder) }
        let choice = RemovalChoice(deleteBranch: request.told.branchChoice)
        let deleter = engine.deleter
        guard case .success(let read) = await deleter.groupRead(delete, agents: engine.deleteAgents()),
            await deleter.groupAgentRefusal(read, of: group, choice: choice) == nil
        else { return }
        // Only here, not in the refusal an agent's own Delete shares: that Delete goes as it always did.
        for merged in reads where await deleter.unrecordedFilesKeep(merged) { return }
        _ = await runGroupDelete(
            delete,
            request: request,
            read: read,
            choice: choice,
            params: nil,
            origin: nil,
            byAgent: true,
            mergedInto: into,
            on: engine
        )
    }

    // MARK: - The engine's own checks

    /// Checks soon, by itself, the agents' children of `project`, unless a client follows its list then.
    ///
    /// A client that has the project open asks for the checks its own refreshes and agents call for. One that has it
    /// not, such as a Mac connected to a server whose project it never opened, asks for none.
    func scheduleMergedChildren(of project: URL, on engine: isolated some RemovalsEngine) {
        mergeChecks.pending[PathKey.normalized(project)] = project
        guard mergeChecks.running == nil else { return }
        mergeChecks.running = engine.background.run {
            await engine.isolated { await $0.removals.runPendingMergedChildren(on: $0) }
        }
    }

    /// Checks the children of `project` once it is laid out, the first time this run and then now and then
    /// (``MergedChildChecks/layoutEvery``): a layout comes with every read of its list.
    func scheduleMergedChildren(laidOut project: URL, now: Date = Date(), on engine: isolated some RemovalsEngine) {
        let key = PathKey.normalized(project)
        if let last = mergeChecks.laidOut[key], now.timeIntervalSince(last) < MergedChildChecks.layoutEvery {
            return
        }
        mergeChecks.laidOut[key] = now
        scheduleMergedChildren(of: project, on: engine)
    }

    /// Checks the children of the agent's project in the pane `agentID` once its turn ended: it may have merged one, or
    /// be the agent of one merged before.
    func scheduleMergedChildren(after agentID: String, on engine: isolated some RemovalsEngine) {
        guard let placed = engine.places.workspace(of: agentID) else { return }
        scheduleMergedChildren(of: URL(filePath: placed.project, directoryHint: .isDirectory), on: engine)
    }

    private func runPendingMergedChildren(on engine: isolated some RemovalsEngine) async {
        try? await Task.sleep(for: Self.mergedChildrenSettle)
        while let (key, project) = mergeChecks.pending.first {
            mergeChecks.pending[key] = nil
            // A window that follows the list asks for its own: a layout comes just before its first read of the list.
            let followers = await engine.lists.followers(of: project)
            guard !followers.contains(where: engine.appliesWindowActions) else { continue }
            await checkOwnMergedChildren(of: project, on: engine)
        }
        mergeChecks.running = nil
    }

    /// Checks every agent's child `project` has, of one repository and of several, from the engine's own facts: its
    /// preferences, its agents' places and turns.
    ///
    /// A folder of several repositories without git is never laid out: its workspaces are checked all the same.
    private func checkOwnMergedChildren(of project: URL, on engine: isolated some RemovalsEngine) async {
        var children = await ownMergedGroups(of: project, on: engine)
        let layout = await engine.lists.layout(of: project)
        if let layout, let listed = await listed(project, layout: layout, on: engine) {
            children += await ownMergedChildren(of: project, listed: listed, on: engine)
        }
        guard !children.isEmpty else { return }
        let request = MergedChildrenRequest(project: project, layout: layout, children: children)
        _ = await mergedChildren(request, on: engine)
    }

    /// The agents' children of one repository `listed` holds, told from the engine's own facts.
    private func ownMergedChildren(of project: URL, listed: Inventory, on engine: isolated some RemovalsEngine) async
        -> [MergedChildTold]
    {
        let preferences = await engine.preferences.entry(for: project)
        var children: [MergedChildTold] = []
        for entry in listed.entries where entry.marker?.createdBy == .agent && entry.kind.isWorkspace {
            guard entry.marker?.groupID == nil, let branch = entry.worktree.branch else { continue }
            let path = entry.worktree.path
            // The name Rename gave it, as the window shows it and its teardown's environment says it.
            let name = WorkspaceTitle.shown(
                renamed: preferences.workspaceNames[PathKey.normalized(path)],
                branch: entry.kind == .workspace ? branch : nil,
                folderName: entry.marker?.name ?? path.lastPathComponent
            )
            let told = DeleteTold(
                name: name,
                toolName: name,
                mergedTip: nil,
                agentFilesBaseName: nil,
                preferences: preferences,
                branchChoice: engine.macSettings?.deletedWorkspaceBranch ?? .ifMerged
            )
            let idle = engine.onlyIdleAgentsPlaced(in: [PathKey.normalized(path)])
            children.append(MergedChildTold(workspace: path, told: told, idle: idle))
        }
        return children
    }

    /// The Delete of the workspace of several repositories `group` as the engine tells it with no client.
    ///
    /// Told from the engine's own facts: the record, the projects' layouts and preferences and the folder's
    /// repositories on disk; the branch goes as Settings say by default. With it, the Delete of its folder as one
    /// workspace, for the name it goes by.
    func groupDeleteTold(of group: WorkspaceGroup, on engine: isolated some RemovalsEngine) async
        -> (group: GroupDeleteTold, folder: DeleteTold)
    {
        let rootPreferences = await engine.preferences.entry(for: group.root)
        let rootKey = PathKey.normalized(group.root)
        let rootIsRepository = group.members.contains { PathKey.normalized($0.project) == rootKey }
        let nested = NestedRepositories.firstLevel(in: group.root).sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }
        // The name Rename gave it, as the window shows it.
        let name = WorkspaceTitle.shown(
            renamed: rootPreferences.workspaceNames[PathKey.normalized(group.folder)],
            branch: group.branch,
            folderName: group.name
        )
        var members: [GroupDeleteTold.Member] = []
        for member in group.members {
            members.append(
                GroupDeleteTold.Member(
                    project: member.project,
                    layout: await engine.lists.layout(of: member.project),
                    preferences: await engine.preferences.entry(for: member.project),
                    toolName: name
                )
            )
        }
        let told = GroupDeleteTold(
            name: name,
            branchChoice: engine.macSettings?.deletedWorkspaceBranch ?? .ifMerged,
            rootIsRepository: rootIsRepository,
            rootProjects: (rootIsRepository ? [group.root] : []) + nested,
            rootPreferences: rootPreferences,
            members: members
        )
        let folder = DeleteTold(
            name: name,
            toolName: name,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: rootPreferences,
            branchChoice: engine.macSettings?.deletedWorkspaceBranch ?? .ifMerged
        )
        return (told, folder)
    }

    /// The agents' workspaces of several repositories of the folder `project`, or that `project` is in, told from the
    /// engine's own facts: the records, the projects' layouts and preferences, the folder's repositories on disk and
    /// its agents' places and turns.
    ///
    /// A project whose layout the engine does not know keeps its workspace: the read refuses it.
    private func ownMergedGroups(of project: URL, on engine: isolated some RemovalsEngine) async -> [MergedChildTold] {
        let key = PathKey.normalized(project)
        let records = await engine.groups.load().filter { group in
            group.createdBy == .agent
                && (PathKey.normalized(group.root) == key
                    || group.members.contains { PathKey.normalized($0.project) == key })
        }
        var children: [MergedChildTold] = []
        for group in records {
            let (told, deleteTold) = await groupDeleteTold(of: group, on: engine)
            children.append(
                MergedChildTold(
                    workspace: group.folder,
                    told: deleteTold,
                    group: GroupDeleteRequest(group: group.id, caller: "", told: told),
                    idle: engine.onlyIdleAgentsPlaced(in: Self.folders(of: group))
                )
            )
        }
        return children
    }

    // MARK: - Parts

    /// True while a Merge or Delete runs for the workspace at the normalized path `key`, a folder inside it or the
    /// folder it is in.
    private func isClaimed(_ key: String) -> Bool {
        removing.contains { PathKey.isWithin($0, key) || PathKey.isWithin(key, $0) }
    }

    /// True when `worktree` was seen ahead of where it merges, by the engine or by the client that asks.
    private func wasSeenAhead(_ worktree: MergedChildChecks.Worktree, by child: MergedChildTold) -> Bool {
        mergeChecks.seenAhead.contains(worktree) || child.seenAhead.contains(worktree.path)
    }

    /// Keeps that `worktree` is `ahead` of where it merges, for the answer and for the engine's next check.
    private func noteAhead(
        _ ahead: Int?,
        of worktree: MergedChildChecks.Worktree,
        in answer: inout MergedChildrenAnswer
    ) {
        guard let ahead else { return }
        answer.ahead[worktree.path] = ahead
        guard ahead > 0 else { return }
        if mergeChecks.seenAhead.count >= MergedChildChecks.seenAheadLimit { mergeChecks.seenAhead = [] }
        mergeChecks.seenAhead.insert(worktree)
    }

    /// The worktrees of `project` as git lists them now, `nil` when they cannot be read.
    private func listed(_ project: URL, layout: WorktreeLayout, on engine: isolated some RemovalsEngine) async
        -> Inventory?
    {
        try? await engine.deleter.inventory.inventory(
            of: project,
            inRepositoryFolder: layout.inRepositoryFolder,
            drakkarRoot: layout.root
        )
    }

    /// The worktree at `path` as git lists it now in `project`, `nil` when it is not listed.
    private func listedEntry(
        _ path: URL,
        of project: URL,
        layout: WorktreeLayout,
        on engine: isolated some RemovalsEngine
    ) async -> ClassifiedWorktree? {
        let key = PathKey.normalized(path)
        let listed = await listed(project, layout: layout, on: engine)
        return listed?.entries.first { PathKey.normalized($0.worktree.path) == key }
    }

    /// Tells the clients how the removal of a merged child ended, and what it carried of its agent files.
    private func tellMergedEnd(
        of request: WorkspaceDeleteRequest,
        _ outcome: DeleteEnded.Outcome,
        _ carried: CarriedAgentFiles?,
        into target: MergeTarget,
        notRestored: [RestoreFailure]? = nil,
        on engine: isolated some RemovalsEngine
    ) {
        var folders: [URL] = []
        if case .removed(let result, _) = outcome { folders = result.folders }
        let ended = DeleteEnded(
            project: request.project,
            workspace: request.workspace,
            name: request.told.name,
            caller: "",
            folders: folders,
            outcome: outcome,
            carried: carried,
            target: target.branch,
            mergedInto: target,
            notRestored: notRestored
        )
        engine.noteInBacklog(ended)
        publish(DeleteNews.ended(ended), about: request.workspace, on: engine)
    }
}
