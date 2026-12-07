import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What a tab shows.
package enum TabContent: Sendable, Hashable {
    /// Terminal panes in splits.
    case panes
    /// A view another part of the app provides, such as a file.
    case custom(CustomTabContent)
}

/// A tab whose view comes from a provider registered by kind.
///
/// Opening the same kind and key again switches to the open tab instead of adding one.
package struct CustomTabContent: Sendable, Hashable {
    /// The kind of a file's tab: its key and the tab's id are the editor document's id.
    package static let fileKind = "file"

    /// Which provider draws the tab, such as `commit-diff`.
    package var kind: String
    /// What it shows, such as a commit hash and path.
    package var key: String
    package var title: String
    /// Glyph before the title.
    package var glyph: String

    package init(kind: String, key: String, title: String, glyph: String = "") {
        self.kind = kind
        self.key = key
        self.title = title
        self.glyph = glyph
    }
}

/// A tab of the project: panes in one working copy, split into a tree.
@Observable
package final class TabModel: Identifiable {
    package let id: UUID
    /// The working copy the tab's panes run in: the project root or a worktree; a retired agent's Resume
    /// moves the tab to the folder it resumes in.
    package internal(set) var workspacePath: URL
    package let content: TabContent
    /// Title the user gave the tab with Rename, or the app when it opened the tab for a task; `nil` for the automatic
    /// one.
    package internal(set) var customTitle: String?
    package internal(set) var tree: PaneTree?
    package internal(set) var panes: [UUID: PaneModel] = [:]
    /// The pane with keyboard focus; the UI reports it.
    package var focusedPaneID: UUID?
    /// False after "Keep running in the background": the tab left the strip, its panes still run.
    package internal(set) var isOpen = true

    init(id: UUID = UUID(), workspacePath: URL, content: TabContent = .panes) {
        self.id = id
        self.workspacePath = workspacePath
        self.content = content
    }

    /// True for the tab of a file open in the editor, which has the editor document's id.
    package var isFile: Bool {
        if case .custom(let content) = content { return content.kind == CustomTabContent.fileKind }
        return false
    }

    /// Panes top-left to bottom-right.
    package var orderedPanes: [PaneModel] {
        tree?.leaves.compactMap { panes[$0] } ?? []
    }

    /// The pane that has focus, or the first one.
    package var focusedPane: PaneModel? {
        focusedPaneID.flatMap { panes[$0] } ?? orderedPanes.first
    }

    /// The most important status of the tab's panes.
    package var status: AgentStatus {
        AgentStatus.rollup(orderedPanes.map(\.displayStatus))
    }

    /// True while an agent of the tab works or waits: for an answer, its subagents or its workspaces.
    ///
    /// Closing the tab asks first then: an agent closed while it waits for the workspaces it created misses
    /// their reports, which Keep running keeps.
    package var isBusy: Bool {
        orderedPanes.contains { $0.kind.isAgent && $0.displayStatus.isBusy }
    }

    /// True when stopping an agent of the tab would interrupt work that is its own.
    ///
    /// It works or waits for an answer or its subagents. One that waits only for the workspaces it created
    /// loses none, so Quit and closing the project do not count it: the workspaces' agents count themselves.
    package var closingInterrupts: Bool {
        orderedPanes.contains { $0.kind.isAgent && $0.displayStatus.closingInterrupts }
    }

    /// What the first pane runs: the tab's glyph.
    package var primaryKind: AgentKind {
        orderedPanes.first?.kind ?? .shell
    }

    /// The agent pane with the most important status, which the tab, its row and its close dialog show;
    /// the first on a tie.
    package var statusPane: PaneModel? {
        let agents = orderedPanes.filter { $0.kind.isAgent }
        let worst = AgentStatus.rollup(agents.map(\.displayStatus))
        return agents.first { $0.displayStatus.rollupRank == worst.rollupRank }
    }

    /// The first agent pane, whose session the tab shows.
    package var agentPane: PaneModel? {
        orderedPanes.first { $0.kind.isAgent }
    }

    /// The pane the tab is named after: the agent that had focus last, the first on a tie; without an agent, the pane
    /// that has focus.
    package var titlePane: PaneModel? {
        // Through the observed focus, so the title follows a click into another agent.
        if let focused = focusedPane, focused.kind.isAgent { return focused }
        let agents = orderedPanes.filter { $0.kind.isAgent }
        return agents.max { $0.focusOrder < $1.focusOrder } ?? focusedPane
    }

    /// Set when the tab's workspace was deleted and none of its agents resumed since: it keeps only
    /// their last screens and belongs to no copy.
    package var retirement: PaneRetirement? {
        let panes = orderedPanes
        guard panes.allSatisfy({ $0.retirement != nil }) else { return nil }
        return panes.first?.retirement
    }

    func add(_ pane: PaneModel, beside target: UUID?, axis: SplitAxis) {
        panes[pane.id] = pane
        if let tree, let target {
            self.tree = tree.inserting(pane.id, beside: target, axis: axis)
        } else if let tree {
            self.tree = tree.inserting(pane.id, beside: tree.leaves.last ?? tree.firstLeaf, axis: axis)
        } else {
            tree = .pane(pane.id)
        }
        focusedPaneID = pane.id
    }

    /// Puts a pane in the right half of the tab, the panes it had staying on the left.
    func addRight(_ pane: PaneModel) {
        panes[pane.id] = pane
        tree = tree?.addingRight(pane.id) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Puts a pane in the bottom half of the tab, the panes it had staying on top.
    func addBelow(_ pane: PaneModel) {
        panes[pane.id] = pane
        tree = tree?.addingBelow(pane.id) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Splits pane `target` 50/50 and puts `pane` in the half on `edge`.
    func insert(_ pane: PaneModel, at edge: PaneEdge, of target: UUID) {
        panes[pane.id] = pane
        tree = tree?.inserting(pane.id, at: edge, of: target) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Swaps two panes of this tab in place.
    func swap(_ one: UUID, _ other: UUID) {
        tree = tree?.swapping(one, other)
    }

    /// Puts `pane` where pane `old` was; `old` leaves the tab.
    func replace(_ old: UUID, with pane: PaneModel) {
        panes[old] = nil
        panes[pane.id] = pane
        tree = tree?.replacing(old, with: pane.id)
        if focusedPaneID == old { focusedPaneID = pane.id }
    }

    /// Removes a pane; returns false when the tab has no panes left.
    func remove(_ paneID: UUID) -> Bool {
        panes[paneID] = nil
        let neighbor = tree?.neighbor(of: paneID)
        tree = tree?.removing(paneID)
        if focusedPaneID == paneID { focusedPaneID = neighbor ?? tree?.firstLeaf }
        return tree != nil
    }

    func setOpen(_ open: Bool) {
        isOpen = open
    }

    func rename(_ title: String?) {
        customTitle = title
    }

    /// The tab as the next launch or ⇧⌘T opens it again; `nil` when none of its panes can be saved.
    var savedLayout: TabLayout? {
        // Its processes and folder are gone: the sessions are in Sessions, the tab does not come back.
        // An agent that did not resume with the others stays behind.
        let saved = { (id: UUID) in self.panes[id].flatMap { $0.retirement == nil ? $0.persistedState : nil } }
        guard retirement == nil, let content = tree?.layout(saved) else { return nil }
        return TabLayout(title: customTitle, content: content, inBackground: isOpen ? nil : true)
    }
}

/// Whether a working copy's folder is on disk.
package enum WorkspaceAvailability: Sendable, Hashable {
    case present
    /// The folder is gone, or git no longer lists it; its tabs and agents keep running until Forget.
    case missing
}

/// Where a workspace came from: its parent, the parent's branch, its task and who asked for it.
struct WorkspaceOrigin: Equatable {
    var parent: URL?
    var parentBranch: String?
    var task: String?
    var createdBy: WorkspaceCreator = .user
    var requester = AgentRequester()

    init(
        parent: URL?,
        parentBranch: String?,
        task: String?,
        createdBy: WorkspaceCreator,
        requester: AgentRequester = AgentRequester()
    ) {
        self.parent = parent
        self.parentBranch = parentBranch
        self.task = task
        self.createdBy = createdBy
        self.requester = requester
    }

    init(marker: DrakkarWorktreeMarker) {
        self.init(
            parent: marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) },
            parentBranch: marker.parentBranch,
            task: marker.task,
            createdBy: marker.createdBy,
            requester: AgentRequester(pane: marker.paneID, session: marker.sessionID)
        )
    }
}

/// The agent that asked for a child workspace or a subagent's copy, as the marker names it.
package struct AgentRequester: Sendable, Hashable {
    /// Its pane's ``PaneModel/agentID``; markers written before Drakkar recorded it have none.
    package var pane: String?
    /// Its session when it asked; after a relaunch the pane has another id while the resumed session
    /// keeps this one. `/clear` starts another session in the same pane, which a child workspace's
    /// marker follows and an agent's copy's does not.
    package var session: String?

    package init(pane: String? = nil, session: String? = nil) {
        self.pane = pane
        self.session = session
    }
}

/// A working copy shown in the sidebar: the project's own checkout, a workspace, an agent's copy or
/// another worktree of the repository.
@Observable
package final class WorkspaceModel: Identifiable {
    package var id: URL { path }
    package let path: URL
    /// True for the project's own checkout (YOUR BRANCH or YOUR FOLDER).
    package let isMain: Bool
    /// What the worktree is to Drakkar; `.main` for the project's own checkout.
    package internal(set) var kind: WorktreeKind
    package internal(set) var availability: WorkspaceAvailability = .present
    /// The copy this one is shown under: for an agent's copy the main checkout or a workspace, for a
    /// child workspace its parent workspace while that is listed; `nil` for the others.
    package internal(set) var parentPath: URL?
    /// The workspace its marker says it was made from, listed or gone; `nil` for one made from the
    /// main checkout.
    package internal(set) var markerParent: URL?
    /// The marker id of the workspace it was made from; `nil` for one made from the main checkout or
    /// before markers kept it.
    var markerParentID: UUID?
    /// True once it came back from the trash: Drakkar no longer removes it by itself when it is merged.
    private(set) var cameBackFromTrash = false
    /// The id of its own marker, `nil` until the inventory lists it.
    var markerID: UUID?
    /// The branch its marker says it was made on, `nil` without a marker.
    package internal(set) var markerBranch: String?
    /// The branch of the parent when the workspace was made, from its marker.
    package internal(set) var parentBranch: String?
    /// What the workspace was made to do, from its marker.
    package internal(set) var task: String?
    /// Who asked for the workspace; the user for any other copy.
    package internal(set) var createdBy: WorkspaceCreator = .user
    /// The agent that asked for the child workspace or copy, from its marker or its creation.
    var requester = AgentRequester()
    /// The lock git keeps on the worktree, `nil` when it is not locked.
    package internal(set) var lock: WorktreeLock?
    /// What keeps the worktree busy, Drakkar's tabs included; `nil` until ``ProjectStore/refreshBusy(workRead:)``
    /// checked it.
    package internal(set) var busyReasons: [BusyReason]?
    /// Files with uncommitted changes, nested worktrees left out, `nil` until read.
    ///
    /// Agents' copies get it with their line counts and from ``ProjectStore/refreshBusy(workRead:)``, external
    /// worktrees from the latter, workspaces an agent made or that have children with their line counts;
    /// other workspaces never.
    package internal(set) var uncommittedCount: Int?
    /// Commits of the branch that no other branch has; read on demand like ``uncommittedCount``.
    package internal(set) var uniqueCommits: Int?
    /// Commits of the branch that its base does not have; read with the line counts, `nil` until then.
    ///
    /// An agent's copy gets it against its parent's branch, with its line counts and from
    /// ``ProjectStore/refreshBusy(workRead:)``.
    package internal(set) var commitsAhead: Int?
    /// True for an agent's copy whose commits ``commitsAhead`` counts are in its parent's branch as
    /// changes: squashed or cherry-picked there, so merging it would change no file.
    package internal(set) var changesInParent = false
    /// Agent files an agent's copy changed and did not carry into its parent, read with
    /// ``uncommittedCount``: they keep the copy like uncommitted files.
    package internal(set) var agentFileEdits = AgentFileEdits.none
    /// The number of the refs read (``ProjectStore/refsReads``) the work shown above was read with: work
    /// read with older refs does not replace it.
    @ObservationIgnored var workRefsRead = 0
    /// The commits of a subagent's copy and of its parent's branch when a refresh last sent it to the
    /// removal check; `nil` while the copy holds work or before any.
    @ObservationIgnored var removalCheckedAt: CopyCommits?
    /// True once a merge check saw the branch with commits its parent's branch lacked: its own work,
    /// so nothing ahead later means it was merged, even by a fast-forward.
    @ObservationIgnored private(set) var wasAhead = false
    /// The workspace of a folder of several repositories the copy is, or is a project of
    /// (``WorkspaceGroup/id``); `nil` for any other copy.
    package internal(set) var groupID: UUID?
    /// The workspace's block of ports, as its marker says; `nil` for the main checkout and other copies.
    ///
    /// For a workspace of several repositories and its projects' worktrees, the workspace's whole block, as
    /// its folder's panes get it: each project's own ten stays in its marker, for its setup and teardown.
    package internal(set) var ports: PortBlock?
    /// Branch checked out there.
    package internal(set) var branch: String?
    /// Folder name, `ws-N` for workspaces.
    package internal(set) var folderName: String
    /// Name the user gave it with Rename; the branch and folder keep theirs.
    package internal(set) var displayName: String?
    /// Lines added and removed: uncommitted for the main checkout, since the fork for a workspace,
    /// against the parent's branch for an agent's copy and against the main branch for an external one.
    package internal(set) var additions = 0
    package internal(set) var deletions = 0
    /// Files changed, counted like ``additions``.
    package internal(set) var changedFiles = 0
    /// The agent the user stopped from the close dialog; the row says `stopped`, a shell's `shell · stopped`.
    package internal(set) var stoppedAgent: AgentKind?
    /// Tip of the branch when Review merged it into the main branch; cleared once the branch moves on.
    package internal(set) var mergedTip: String?
    /// The commit of the target branch that holds the merge: the merge or squash commit, or the tip
    /// itself; once the target branch lost it (a reset there), the merge is forgotten.
    package internal(set) var mergeCommit: String?
    /// The commit the branch was at when a count last saw it ahead of the branch it merges into, and
    /// that branch: the same target then reaching that very commit means a merge, a reset of the branch
    /// does not.
    @ObservationIgnored private(set) var aheadTip: (commit: String, target: String)?
    /// True when the copy has its own agent files Drakkar carries to and from its base, as the last
    /// check found; false for the main checkout and copies made with links or without a record.
    package internal(set) var syncsAgentFiles = false
    /// True when the last check found its agent files made from another base than the one it merges
    /// into now (its parent went away): nothing carries them, so nothing waits for them either.
    package internal(set) var agentFilesElsewhere = false
    /// Agent files a carry could not write because both sides changed them, as the last check found.
    package internal(set) var agentFileConflicts: [AgentFileConflict] = []
    /// The merge or rebase stopped halfway in the workspace, as its last count read it; `nil` when none is,
    /// and for any copy other than a workspace.
    ///
    /// The sidebar row says it in yellow (``ProjectStore/note(for:)``), Merge and Push wait for
    /// it (``mergeBlock``); the agent's status (``ProjectStore/status(of:)``) does not change for it.
    package internal(set) var stoppedOperation: GitOperation?
    /// Counts the git reads of the copy that a change on disk or a git action asked for.
    ///
    /// Review reads its changes again when it moves: a new file, a commit or an edit that leaves the
    /// line counts as they were changes nothing else it could watch.
    package internal(set) var gitRevision = 0
    /// What ran in the workspace's last tab, to start it again on click.
    var lastAgent: AgentKind?
    var lastSessionID: String?

    init(path: URL, isMain: Bool, branch: String?, folderName: String, kind: WorktreeKind? = nil) {
        self.path = path
        self.isMain = isMain
        self.branch = branch
        self.folderName = folderName
        self.kind = kind ?? (isMain ? .main : .workspace)
    }

    /// The name in the sidebar and on its tab.
    ///
    /// A workspace in the workspace root goes by its branch without the type, `login-redirect` for
    /// `feature/login-redirect`: after Push renames `ws-4` to `type/slug` the folder keeps its old name.
    package var name: String {
        // A rebase stopped in it detaches HEAD: the name stays the branch it replays.
        WorkspaceTitle.shown(
            renamed: displayName,
            branch: kind == .workspace ? workingBranch : nil,
            folderName: folderName
        )
    }

    /// True when something other than an agent's dead lock keeps the worktree busy; false until checked.
    package var isBusy: Bool {
        busyReasons?.contains(where: \.needsConfirmation) ?? false
    }

    /// The agent that made the copy, such as `Claude`; `nil` for any other worktree.
    package var ownerName: String? {
        if case .agent(let owner) = kind { owner.displayName } else { nil }
    }

    /// True for an agent's copy that the agent removes itself once done, such as a Claude subagent's.
    package var isDisposable: Bool {
        if case .agent(let owner) = kind { owner.isDisposable } else { false }
    }

    /// True for a workspace Drakkar made, in the workspace root or the old in-repository folder.
    package var isWorkspace: Bool {
        kind == .workspace || kind == .legacyWorkspace
    }

    /// The state of an agent's copy for its sidebar row; `nil` for any other worktree.
    package var copyState: AgentCopyState? {
        guard case .agent(let owner) = kind else { return nil }
        return AgentCopyState(owner: owner, busy: busyReasons, work: copyWork)
    }

    /// What the copy holds that its parent lacks, as the last checks read it.
    package var copyWork: CopyWork {
        CopyWork(
            uncommitted: uncommittedCount,
            uniqueCommits: uniqueCommits,
            commitsAhead: commitsAhead,
            changesInParent: changesInParent,
            agentFileEdits: agentFileEdits,
            additions: additions,
            deletions: deletions
        )
    }

    func update(branch: String?) {
        if self.branch != branch { self.branch = branch }
    }

    /// Takes what a fresh inventory says about the worktree.
    ///
    /// A workspace's ``parentPath`` is left to ``ProjectStore``, which knows whether its parent is listed.
    func update(from entry: ClassifiedWorktree, parent: URL?, availability: WorkspaceAvailability) {
        update(branch: entry.worktree.branch)
        if kind != entry.kind { kind = entry.kind }
        if !isWorkspace, parentPath != parent { parentPath = parent }
        if lock != entry.lock { lock = entry.lock }
        if self.availability != availability { self.availability = availability }
        if let marker = entry.marker { update(marker: marker) }
    }

    /// Takes what its marker records: ports, ids, the branch it was made on, who asked, its origin.
    private func update(marker: DrakkarWorktreeMarker) {
        // A subagent's copy of a project of such a workspace names it too, but is no project of it.
        let group = marker.createdBy == .subagent ? nil : marker.groupID
        if groupID != group { groupID = group }
        // Listed before the hook wrote its marker, a project's copy in such a copy went by its project's folder.
        if marker.createdBy == .subagent, folderName != marker.name { folderName = marker.name }
        if let block = marker.groupPorts ?? marker.ports { update(ports: block) }
        if markerID != marker.id { markerID = marker.id }
        if markerBranch != marker.branch { markerBranch = marker.branch }
        if markerParentID != marker.parentID { markerParentID = marker.parentID }
        if cameBackFromTrash != marker.cameBackFromTrash { cameBackFromTrash = marker.cameBackFromTrash }
        update(origin: WorkspaceOrigin(marker: marker))
    }

    /// Takes the block of ports its marker holds, or was just given.
    func update(ports: PortBlock?) {
        if self.ports != ports { self.ports = ports }
    }

    /// Takes where the workspace came from, as its marker or its creation says.
    func update(origin: WorkspaceOrigin) {
        if markerParent != origin.parent { markerParent = origin.parent }
        if parentBranch != origin.parentBranch { parentBranch = origin.parentBranch }
        if task != origin.task { task = origin.task }
        if createdBy != origin.createdBy { createdBy = origin.createdBy }
        if requester != origin.requester { requester = origin.requester }
    }

    func update(parentPath: URL?) {
        if self.parentPath != parentPath { self.parentPath = parentPath }
    }

    func markMissing() {
        if availability != .missing { availability = .missing }
    }

    func update(additions: Int, deletions: Int, files: Int? = nil) {
        if self.additions != additions { self.additions = additions }
        if self.deletions != deletions { self.deletions = deletions }
        if let files, changedFiles != files { changedFiles = files }
    }

    func update(commitsAhead: Int?) {
        if self.commitsAhead != commitsAhead { self.commitsAhead = commitsAhead }
    }

    func update(commitsAhead: Int?, changesInParent: Bool) {
        update(commitsAhead: commitsAhead)
        if self.changesInParent != changesInParent { self.changesInParent = changesInParent }
    }

    func update(agentFileEdits: AgentFileEdits) {
        if self.agentFileEdits != agentFileEdits { self.agentFileEdits = agentFileEdits }
    }

    /// Takes the commits and agent-file edits an agent's copy holds against its parent.
    func update(agentWork work: CopyWork) {
        update(commitsAhead: work.commitsAhead, changesInParent: work.changesInParent)
        update(agentFileEdits: work.agentFileEdits)
    }

    /// Notes that a merge check saw the branch ahead of its parent's.
    func noteCommitsAhead() {
        wasAhead = true
    }

    func update(uncommitted: Int?) {
        if uncommittedCount != uncommitted { uncommittedCount = uncommitted }
    }

    func update(operation: GitOperation?) {
        if stoppedOperation != operation { stoppedOperation = operation }
    }

    /// The branch the workspace works on: the one checked out, or while a rebase stopped in it the one
    /// that rebase replays, which git has no longer checked out.
    package var workingBranch: String? {
        guard branch == nil, let stopped = stoppedOperation, stopped.isRebase else { return branch }
        return stopped.branch
    }

    func update(uniqueCommits: Int?) {
        if self.uniqueCommits != uniqueCommits { self.uniqueCommits = uniqueCommits }
    }

    func update(busy: [BusyReason]) {
        if busyReasons != busy { busyReasons = busy }
    }

    func update(busy: [BusyReason], uncommitted: Int?, uniqueCommits: Int?) {
        update(busy: busy)
        update(uncommitted: uncommitted)
        update(uniqueCommits: uniqueCommits)
    }

    func rename(_ name: String?) {
        displayName = name
    }

    /// True after a merge into the main branch, while the branch has nothing new: the row says "merged".
    package var isMerged: Bool {
        mergedTip != nil
    }

    /// Notes the branch merged at `tip`, held in the target branch by `commit`; `nil` forgets it.
    func markMerged(tip: String?, commit: String? = nil) {
        mergedTip = tip
        mergeCommit = tip == nil ? nil : commit ?? tip
    }

    /// Remembers the commit a count saw the branch ahead of `target` at; `nil` once it is not ahead.
    func noteAhead(at tip: (commit: String, target: String)?) {
        aheadTip = tip
    }

    func markStopped(_ agent: AgentKind?) {
        stoppedAgent = agent
    }
}
