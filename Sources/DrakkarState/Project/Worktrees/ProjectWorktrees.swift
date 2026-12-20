import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the lists of a project's copies take from the app: the names kept for its workspaces, the trash that keeps
/// the names of the workspaces in it, the Inbox points a missing row holds, and the question before closing a busy tab.
@MainActor
protocol ProjectWorktreesApp: AnyObject {
    var settings: Settings { get }
    var inbox: InboxStore { get }
    var trash: TrashKeeper { get }
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
}

extension AppStore: ProjectWorktreesApp {}

/// What the lists of a project's copies need from the project: its dialog and notice, its files, Review and
/// conversations, which follow the copies that go, the merges and the backlog a count can change, and the
/// members of a folder of several repositories, whose worktrees make its workspaces' rows.
@MainActor
protocol ProjectWorktreesDelegate: AnyObject {
    var dialog: ProjectDialog? { get set }
    var notice: ProjectNotice? { get set }
    var files: FilesStore? { get }
    /// The hidden stores of the repositories of the folder.
    var members: [ProjectStore] { get }
    func workspace(at path: URL) -> WorkspaceModel?
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    func forgetMergeIfMoved(_ workspace: WorkspaceModel) async
    func scheduleMergeChecks(after refreshed: [WorkspaceModel])
    func noteMergedInBacklog(_ workspace: WorkspaceModel, commit: String?, wholeGroup: Bool)
    func noteMergeUndoneInBacklog(_ workspace: WorkspaceModel)
    func noteWorkspaceDeleted(at path: String, batch: UUID?, wasMerged: Bool)
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember]
    func tellWorkspacesLost(present: Set<ObjectIdentifier>)
    /// Tells the conversations about the place's code that the copies were listed.
    func copiesListed()
    /// Tells the conversations about the place's code that the copy at `path` left the lists.
    func copyGone(_ path: URL)
    /// Drops the Review notes and choices kept for the copy at `path`.
    func forgetReviewNotes(at path: URL)
}

extension ProjectStore: ProjectWorktreesDelegate {
    func copiesListed() {
        askStore?.copiesListed()
    }

    func copyGone(_ path: URL) {
        askStore?.copyGone(path)
    }

    func forgetReviewNotes(at path: URL) {
        // Review may not be open yet: its notes kept from the last launch still name the path.
        (review ?? app?.reviews?.store(for: self))?.forget(copyAt: path)
    }
}

extension ProjectStore {
    /// See ``ProjectWorktrees/additionalDirectories(of:)``.
    func additionalDirectories(of tab: TabModel) -> [URL] {
        worktrees.additionalDirectories(of: tab)
    }

    /// See ``ProjectWorktrees/projectsLeftOut(of:)``.
    func projectsLeftOut(of group: WorkspaceGroup) -> [URL] {
        worktrees.projectsLeftOut(of: group)
    }

    /// See ``ProjectWorktrees/forgetGoneNames(_:keeping:purged:)``.
    func forgetGoneNames(_ savedNames: [String: String], keeping present: Set<String>, purged: Set<String>? = nil) {
        worktrees.forgetGoneNames(savedNames, keeping: present, purged: purged)
    }
}

/// The lists of a project's working copies: the workspaces, their tree of children, the agents' copies and the
/// external worktrees, brought in line with each worktree list; their line counts and the work and processes that
/// keep them busy; the Forget of a missing one, the variables and ports of their panes.
@MainActor
@Observable
package final class ProjectWorktrees {
    static let log = DrakkarLog(.workspaces)
    /// How many copies a pass reads at once.
    static let copyReadWidth = 4

    /// The project whose copies these are.
    @ObservationIgnored weak var delegate: (any ProjectWorktreesDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The watch on the project's folders: the worktree list, where the workspaces live, and the refreshes.
    let watch: ProjectWatch
    /// The workspaces of the folder of several repositories, whose rows and variables come from their records.
    let groups: WorkspaceGroups
    /// The merges and removals of the project's workspaces under way, which a count leaves to their own end.
    let removals: WorkspaceRemovals
    /// The agents' copies, which wait for their markers, hold work and keep refs read once for a pass.
    let agentCopies: AgentCopies
    /// The setups of the workspaces, which a workspace that leaves the list stops.
    let setups: WorkspaceSetups
    /// The creations of workspaces, whose rows wait until they end and whose agents' tasks go with the workspace.
    let creations: WorkspaceCreation
    /// The project's tabs: a copy's own close with its Forget, and the saved ones wait for their copies.
    let tabState: ProjectTabs
    /// How the window shows the project: the name being renamed goes with its workspace.
    let viewState: ProjectViewState
    @ObservationIgnored weak let app: (any ProjectWorktreesApp)?

    init(
        model: ProjectModel,
        watch: ProjectWatch,
        groups: WorkspaceGroups,
        removals: WorkspaceRemovals,
        agentCopies: AgentCopies,
        setups: WorkspaceSetups,
        creations: WorkspaceCreation,
        tabState: ProjectTabs,
        viewState: ProjectViewState,
        app: (any ProjectWorktreesApp)?
    ) {
        self.model = model
        self.watch = watch
        self.groups = groups
        self.removals = removals
        self.agentCopies = agentCopies
        self.setups = setups
        self.creations = creations
        self.tabState = tabState
        self.viewState = viewState
        self.app = app
    }

    /// The services the copies are read through, over the client the project's machine is reached through now.
    var services: StoreServices { model.services }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferences(for: model.project.root)
        change(&entry)
        app.remember(entry)
    }
}

/// The lists of copies a refresh builds before the store takes them.
private struct CopyLists {
    var workspaces: [WorkspaceModel] = []
    var agents: [URL: [WorkspaceModel]] = [:]
    var external: [WorkspaceModel] = []

    mutating func add(_ model: WorkspaceModel, parent: URL) {
        switch model.kind {
        case .agent: agents[parent, default: []].append(model)
        case .external: external.append(model)
        case .main, .workspace, .inRepositoryWorkspace: workspaces.append(model)
        }
    }
}

extension ProjectWorktrees {
    // MARK: - Lists

    /// Brings the workspaces, agents' copies and external worktrees in line with a fresh inventory.
    ///
    /// Known models are kept, with their tabs, names and counts. A copy git no longer lists, or whose
    /// folder is gone, turns missing while it has tabs, so its agents keep running until Forget; without
    /// tabs it leaves the list. A new subagent's copy stays out until its marker names the tab it goes under
    /// (``AgentCopies/markerWaitStart(of:isKnown:firstListing:)``).
    func adopt(_ inventory: Inventory) {
        let present = model.presentWorkspaces
        defer { delegate?.tellWorkspacesLost(present: present) }
        let before = watch.take(inventory)
        let projectKey = PathKey.normalized(model.project.root)
        let entries = inventory.entries.filter { entry in
            // The checkout the project was opened from may itself be a linked worktree.
            entry.kind != .main && PathKey.normalized(entry.worktree.path) != projectKey
                && !groups.isOthersGroupWorktree(entry)
        }
        let known = Dictionary(
            model.copies.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let savedNames = app?.preferences(for: model.project.root).workspaceNames ?? [:]
        var lists = CopyLists()
        // Workspaces first: agents' copies are placed under them.
        for entry in entries.filter({ $0.kind == .workspace || $0.kind == .inRepositoryWorkspace }) {
            if let model = listedModel(for: entry, parent: nil, known: known, savedNames: savedNames) {
                lists.add(model, parent: self.model.main.path)
            }
        }
        var awaitingMarker: [String: ContinuousClock.Instant] = [:]
        for entry in entries where entry.kind != .workspace && entry.kind != .inRepositoryWorkspace {
            let key = PathKey.normalized(entry.worktree.path)
            if let since = agentCopies.markerWaitStart(
                of: entry,
                isKnown: known[key] != nil,
                firstListing: before == nil
            ) {
                awaitingMarker[key] = since
                if .now < since + agentCopies.markerWait { continue }
            }
            let parent = displayParent(of: entry, in: inventory, workspaces: lists.workspaces)
            let shownParent: URL? = if case .agent = entry.kind { parent } else { nil }
            if let model = listedModel(for: entry, parent: shownParent, known: known, savedNames: savedNames) {
                lists.add(model, parent: parent)
            }
        }
        agentCopies.awaitingMarker = awaitingMarker
        // Copies git stopped listing stay where they were while they have tabs.
        let listed = Set(entries.map { PathKey.normalized($0.worktree.path) })
        for model in self.model.copies
        where !listed.contains(PathKey.normalized(model.path)) && !self.model.tabs(for: model).isEmpty {
            model.markMissing()
            lists.add(model, parent: model.parentPath ?? self.model.main.path)
        }
        lists.workspaces = keepingOrder(lists.workspaces)
        publish(lists)
        agentCopies.recheckCopiesHolding(goneFrom: before, listed: listed)
        tabState.placeUnplacedLayouts(listed: listed)
        forgetGoneNames(savedNames, keeping: Set(model.workspaces.map { PathKey.normalized($0.path) }))
    }

    /// Returns the model for a listed worktree, the known one updated or a new one; `nil` when its folder
    /// is gone and nothing runs there.
    private func listedModel(
        for entry: ClassifiedWorktree,
        parent: URL?,
        known: [String: WorkspaceModel],
        savedNames: [String: String]
    ) -> WorkspaceModel? {
        let key = PathKey.normalized(entry.worktree.path)
        let availability: WorkspaceAvailability = entry.worktree.isPrunable ? .missing : .present
        let model: WorkspaceModel
        if let existing = known[key] {
            model = existing
        } else {
            // A folder that is already gone when first seen has no tabs to keep; one still being
            // created keeps its "creating…" row until its creation adopts it.
            guard availability == .present, !isBeingCreated(entry) else { return nil }
            model = WorkspaceModel(
                path: entry.worktree.path,
                isMain: false,
                branch: entry.worktree.branch,
                // A project of a workspace of several repositories lives in `<name>/<project>`: the marker keeps
                // its name.
                folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent,
                kind: entry.kind
            )
            if entry.kind == .workspace || entry.kind == .inRepositoryWorkspace { model.rename(savedNames[key]) }
        }
        // A missing row stays while a tab or an Inbox point needs it: only its Forget lets the point go.
        if availability == .missing, self.model.tabs(for: model).isEmpty,
            app?.inbox.takesPoint(workspace: key) != true
        {
            return nil
        }
        model.update(from: entry, parent: parent, availability: availability)
        return model
    }

    /// True for a workspace whose creation, here or in another project of a folder, still copies files or runs
    /// its setup: its `ws-N` is still reserved.
    private func isBeingCreated(_ entry: ClassifiedWorktree) -> Bool {
        guard entry.kind == .workspace || entry.kind == .inRepositoryWorkspace else { return false }
        return creations.reservedNames.contains(entry.marker?.name ?? entry.worktree.path.lastPathComponent)
    }

    /// Returns the workspaces with the known ones in their old places and new ones after them, in git's order.
    private func keepingOrder(_ next: [WorkspaceModel]) -> [WorkspaceModel] {
        let old = Dictionary(
            model.workspaces.enumerated().map { ($1.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return next.enumerated()
            .sorted { lhs, rhs in
                (old[lhs.element.path] ?? model.workspaces.count + lhs.offset)
                    < (old[rhs.element.path] ?? model.workspaces.count + rhs.offset)
            }
            .map(\.element)
    }

    /// Takes the new lists, leaving the observed properties alone where nothing changed.
    private func publish(_ lists: CopyLists) {
        if lists.workspaces.map(\.path) != model.workspaces.map(\.path) {
            let kept = Set(lists.workspaces.map { PathKey.normalized($0.path) })
            let gone = model.workspaces.filter { !kept.contains(PathKey.normalized($0.path)) }
            model.workspaces = lists.workspaces
            for workspace in gone { forgetWorkspaceState(at: workspace.path) }
        }
        let listed = Set(
            (lists.workspaces + lists.agents.values.joined() + lists.external).map { PathKey.normalized($0.path) }
        )
        let otherCopiesGone = (model.agentWorktrees.values.joined() + model.externalWorktrees).filter {
            !listed.contains(PathKey.normalized($0.path))
        }
        if lists.agents.mapValues({ $0.map(\.path) }) != model.agentWorktrees.mapValues({ $0.map(\.path) }) {
            model.agentWorktrees = lists.agents
        }
        if lists.external.map(\.path) != model.externalWorktrees.map(\.path) {
            model.externalWorktrees = lists.external
        }
        for copy in otherCopiesGone { delegate?.files?.languages.stopLanguageServers(in: copy.path) }
        rebuildWorkspaceTree()
        watch.copiesWereListed = true
        delegate?.copiesListed()
    }

    /// Adds a workspace that was just created, before the next refresh lists it.
    ///
    /// - Parameters:
    ///   - created: The workspace; its name is its folder name.
    ///   - origin: Its parent, task and creator, as its marker has them; `nil` keeps what is known.
    ///   - ports: Its block of ports, as its marker has it.
    /// - Returns: The workspace's row model.
    @discardableResult
    func adoptCreated(
        _ created: Workspace,
        origin: WorkspaceOrigin? = nil,
        ports: PortBlock? = nil
    ) -> WorkspaceModel {
        let key = PathKey.normalized(created.path)
        let index = model.workspaces.firstIndex { PathKey.normalized($0.path) == key }
        // A refresh may have listed it already; a model of a removed workspace at the same path is
        // left over and gives way, its branch and merge state not this one's.
        if let index, model.workspaces[index].availability == .present,
            model.workspaces[index].branch == created.branch
        {
            let known = model.workspaces[index]
            if let ports { known.update(ports: ports) }
            if let origin { known.update(origin: origin) }
            rebuildWorkspaceTree()
            return known
        }
        let added = WorkspaceModel(
            path: created.path,
            isMain: false,
            branch: created.branch,
            folderName: created.name
        )
        added.update(ports: ports)
        if let origin { added.update(origin: origin) }
        if let index {
            model.workspaces[index] = added
        } else {
            model.workspaces.append(added)
        }
        rebuildWorkspaceTree()
        return added
    }

    /// Renames the branch checked out in `copy` (`git branch -m`) and everything that names it.
    ///
    /// The marker follows the new name, so the copy stays on its own branch: a merged
    /// agent child is still removed by itself and a subagent's copy still cleaned up. A marker that
    /// cannot be written costs only that, and is logged.
    ///
    /// - Parameters:
    ///   - copy: The workspace whose branch is renamed.
    ///   - current: The branch's name now.
    ///   - branch: Its new name.
    /// - Throws: `GitError` when git refuses the rename.
    package func renameBranch(of copy: WorkspaceModel, from current: String, to branch: String) async throws {
        try await services.git.renameBranch(current, to: branch, in: copy.path)
        // A git refresh that listed worktrees before the rename would put the old name back.
        watch.noteWorkspacesChanged()
        copy.update(branch: branch)
        do {
            try await services.worktrees.renameMarkerBranch(current, to: branch, of: copy.path)
        } catch {
            Self.log.error("Renaming a marker's branch failed", error: error)
        }
        // Again after the marker's write: a list read during it holds the old marker.
        watch.noteWorkspacesChanged()
        watch.scheduleRefresh()
    }

    // MARK: - Tree

    /// Puts each workspace under the parent its marker names while that parent is listed; one whose
    /// parent is gone, or the main checkout, is top-level.
    func rebuildWorkspaceTree() {
        let byKey = Dictionary(
            model.workspaces.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var tree: [URL: [WorkspaceModel]] = [:]
        for workspace in model.workspaces {
            let parent = listedParent(of: workspace, in: byKey)
            workspace.update(parentPath: parent?.path)
            if let parent { tree[parent.path, default: []].append(workspace) }
        }
        if tree.mapValues({ $0.map(\.path) }) != model.childWorkspaces.mapValues({ $0.map(\.path) }) {
            model.childWorkspaces = tree
        }
    }

    /// The listed workspace the marker of `workspace` names as its parent; `nil` when it is gone or
    /// the parents run in a loop.
    ///
    /// A marker that keeps its parent's id takes only the workspace with that marker id at the path: a
    /// workspace made there after the parent was deleted is another task, and the child is top-level.
    /// Older markers go by the path alone.
    private func listedParent(of workspace: WorkspaceModel, in byKey: [String: WorkspaceModel]) -> WorkspaceModel? {
        let ownKey = PathKey.normalized(workspace.path)
        guard let declared = workspace.markerParent.map(PathKey.normalized), declared != ownKey,
            let parent = byKey[declared]
        else { return nil }
        if let parentID = workspace.markerParentID, parent.markerID != parentID { return nil }
        // Bounded: markers are files on disk and may name each other.
        var current: WorkspaceModel? = parent
        for _ in 0..<byKey.count {
            guard let step = current?.markerParent.map(PathKey.normalized) else { return parent }
            if step == ownKey { return nil }
            current = byKey[step]
        }
        return parent
    }

    /// Returns the path of the copy an agent's copy is shown under: the main checkout or a workspace.
    ///
    /// A copy nested in another agent's copy goes up to that copy's parent, or straight to the root its
    /// marker names: the copy it was made in may be gone.
    private func displayParent(
        of entry: ClassifiedWorktree,
        in inventory: Inventory,
        workspaces: [WorkspaceModel]
    ) -> URL {
        let keys = Set(workspaces.map { PathKey.normalized($0.path) })
        guard let parent = inventory.copyParent(of: entry, root: model.project.root, workspaces: keys) else {
            return model.main.path
        }
        let key = PathKey.normalized(parent)
        return workspaces.first { PathKey.normalized($0.path) == key }?.path ?? model.main.path
    }

    /// Forgets the saved names of workspace folders that are gone, under the folders workspaces go to.
    ///
    /// A name saved for a folder that is gone would pass to the next workspace made there. Names under
    /// another workspaces folder (Settings changed) are kept for when it comes back, and so are those of
    /// workspaces in the trash, for their Undo. With `purged`, the folders the trash purged, wherever they are, only
    /// their names go; without it, those of every folder under the workspaces folders.
    func forgetGoneNames(_ savedNames: [String: String], keeping present: Set<String>, purged: Set<String>? = nil) {
        let isCandidate: (String) -> Bool
        if let purged {
            isCandidate = { purged.contains($0) }
        } else {
            guard let layout = watch.worktreeLayout else { return }
            let folders = [
                model.project.root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
                layout.workspacesFolder(project: model.project.root),
            ]
            .map(PathKey.normalized)
            isCandidate = { key in folders.contains { PathKey.isStrictlyInside(key, $0) } }
        }
        let trash = app?.trash
        let gone = savedNames.keys.filter { key in
            isCandidate(key) && !present.contains(key) && trash?.keepsWorkspace(at: key) != true
        }
        guard !gone.isEmpty else { return }
        updatePreferences { entry in
            for key in gone { entry.workspaceNames[key] = nil }
        }
    }

    // MARK: - Missing

    /// Forgets a copy whose folder is gone: closes its tabs and stops their agents, drops git's entry for
    /// it when that entry points to the missing folder, and removes its row.
    ///
    /// The sidebar asks first when one of its tabs is busy (``ProjectModel/tabs(for:)``,
    /// ``TabModel/closingInterrupts``). Without an answer from the copy's machine nothing is forgotten.
    package func forgetMissing(_ copy: WorkspaceModel) async {
        guard copy.availability == .missing, !copy.isMain else { return }
        let key = PathKey.normalized(copy.path)
        if let gitdir = watch.inventory?.gitdirs.first(where: { PathKey.normalized($0.key) == key })?.value {
            do {
                try await services.inventory.forgetEntry(gitdir: gitdir)
            } catch WorktreeEntryError.entryNotFound {
                // Already gone: git pruned it, or the user did.
            } catch {
                // The folder came back or the entry is not what it seems; the next refresh shows which.
                delegate?.notice = .failure(title: "\(copy.name) not forgotten", detail: ErrorText.of(error))
                return
            }
        }
        for tab in model.tabs.filter({ $0.workspacePath == copy.path }) {
            tabState.close(tab, answer: .stop)
        }
        if model.workspaces.contains(where: { $0 === copy }) {
            delegate?.noteWorkspaceDeleted(at: key, batch: nil, wasMerged: copy.isMerged)
            model.workspaces.removeAll { $0 === copy }
            forgetWorkspaceState(at: copy.path)
            rebuildWorkspaceTree()
            updatePreferences { $0.workspaceNames[key] = nil }
        }
        for (parent, agentCopies) in model.agentWorktrees where agentCopies.contains(where: { $0 === copy }) {
            model.agentWorktrees[parent] = agentCopies.filter { $0 !== copy }
            delegate?.files?.languages.stopLanguageServers(in: copy.path)
        }
        if model.externalWorktrees.contains(where: { $0 === copy }) {
            model.externalWorktrees.removeAll { $0 === copy }
            delegate?.files?.languages.stopLanguageServers(in: copy.path)
        }
        watch.scheduleRefresh()
    }

    /// Forgets a missing copy, asking first with the close dialog when one of its tabs is busy.
    package func requestForget(_ copy: WorkspaceModel) {
        let busy = model.tabs.filter { $0.workspacePath == copy.path && $0.closingInterrupts }
        guard !busy.isEmpty, app?.settings.askBeforeClosingWorkingAgent ?? true else {
            Task { await forgetMissing(copy) }
            return
        }
        delegate?.dialog = .close(CloseRequest(tabIDs: busy.map(\.id), forgetting: copy.path))
    }

    // MARK: - External actions

    /// Removes git's lock from a worktree (Unlock…), then lists the copies again.
    ///
    /// The sidebar asks first, showing the lock's reason.
    package func unlock(_ copy: WorkspaceModel) async {
        guard copy.lock != nil, !copy.isMain else { return }
        do {
            try await services.git.unlockWorktree(at: copy.path, in: model.project.root)
        } catch {
            delegate?.notice = .failure(title: "\(copy.name) not unlocked", detail: ErrorText.of(error))
            return
        }
        watch.scheduleRefresh()
    }

    // MARK: - Forgetting

    /// Drops what is kept by path for a workspace that left the list, or before a new one takes its
    /// path: its rename field, its agent's task, its setup strip and running setup or full setup, its
    /// last runs, its place in "Run this setup?", its language servers.
    ///
    /// A typed name's path is used again once its folder is gone, so none of this may outlive the workspace.
    /// A new workspace taking the path keeps the servers: the earlier one's stopped as it left the list, and
    /// one the new workspace started may already run there.
    func forgetWorkspaceState(at path: URL, stoppingServers: Bool = true) {
        let key = PathKey.normalized(path)
        if case .workspace(let renamed) = viewState.renaming, PathKey.normalized(renamed) == key {
            viewState.renaming = nil
        }
        creations.agentTasks[key] = nil
        setups.forget(key)
        services.workspaceRuns.forget(key)
        watch.portsAsked.remove(key)
        if stoppingServers { delegate?.files?.languages.stopLanguageServers(in: path) }
        delegate?.copyGone(path)
    }

    /// Drops the state and the Review notes and choices kept for an earlier workspace at `path` before a new one
    /// takes it.
    ///
    /// Review forgets a copy only here and when the user deletes it: one that merely left git's list (a
    /// folder git sees as prunable, a volume not mounted) keeps its unsent notes.
    func forgetEarlierWorkspace(at path: URL) {
        forgetWorkspaceState(at: path, stoppingServers: false)
        delegate?.forgetReviewNotes(at: path)
    }
}
