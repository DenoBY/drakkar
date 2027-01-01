import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// Review of a project: the changes of one working copy in the Changes panel, the diffs of files in tabs, notes on
/// their lines, and the ways a workspace ends (merge, push, delete); changed files are rolled back, added to git or
/// deleted from CHANGED FILES.
///
/// One review per project; its panel follows the workspace in front, and the target picker points it at another copy.
@Observable
package final class ReviewStore {
    /// Lines of context around changes, as `git diff` gives by default.
    static let contextLines = 3
    /// Untracked files larger than this are listed without their lines.
    nonisolated static let largestUntrackedFile = NewFileDiff.largestFile

    package private(set) var changes: ReviewChanges?
    package internal(set) var dialog: ReviewDialog? {
        // This Mac's host keeps a workspace a dialog is open about from a Delete it runs at an agent's end of turn.
        didSet {
            let before = oldValue.flatMap { Self.subject(of: $0) }
            if openDialog?.workspace !== before?.workspace || openDialog?.name != before?.name {
                app?.deletes.tellDialogs()
            }
        }
    }
    /// Changes every time another dialog is shown, so the UI knows to replace it.
    package internal(set) var dialogGeneration = 0
    /// The latest outcome, read as the result of the operation that set it; the notice center shows each new
    /// one (``ReviewStore/holdingNotices(_:)``).
    package internal(set) var notice: ReviewNotice? {
        didSet { noticeRelay.changed(to: notice, from: oldValue) }
    }
    @ObservationIgnored let noticeRelay: NoticeRelay<ReviewNotice>
    /// True while a merge, push, delete or rollback runs.
    package internal(set) var isRunning = false
    /// "Delete local copies of added files" in the Rollback dialog, kept for the next time it opens.
    package internal(set) var deletesAddedCopies = false
    @ObservationIgnored private(set) weak var project: (any ReviewStoreProject)?
    package var reviewedProject: (any ReviewedProject)? { project }
    @ObservationIgnored weak var center: ReviewCenter?
    /// The app the project is open in, as its center tells.
    @ObservationIgnored weak let app: (any ReviewStoreApp)?
    /// What Review keeps of each copy while Drakkar runs.
    let memory = ReviewCopyMemory()
    /// Notes on the lines of the copies and commits, and their drafts.
    package let notebook: ReviewNotebook
    /// The Conflicts dialog and Resolve myself.
    package let conflicts: ReviewConflicts
    /// Merge, Push and Delete of workspaces of one repository.
    package let finish: ReviewFinish
    /// Merge, Push and Delete of workspaces of several repositories.
    package let groupFinish: ReviewGroupFinish
    /// The changes read so far that the panel or a tab shows, by the copy and the commit or the other branch; also an
    /// ended branch's while it has notes.
    private var kept: [ReviewChangesKey: ReviewChanges] = [:]
    /// The copy in front when the panel last followed it (``followShownCopy()``).
    @ObservationIgnored private weak var followed: WorkspaceModel?

    static let log = DrakkarLog(.git)
    static let remote = ReviewBaseLookup.remote

    init(project: any ReviewProject, center: ReviewCenter) {
        self.project = project
        self.center = center
        app = center.app
        noticeRelay = NoticeRelay { [weak project] notice in project?.post(.review(notice), category: .gitReview) }
        notebook = ReviewNotebook(project: project, center: center)
        conflicts = ReviewConflicts(project: project)
        finish = ReviewFinish(project: project, center: center)
        groupFinish = ReviewGroupFinish(project: project, center: center, finish: finish)
        project.review = self
        notebook.delegate = self
        conflicts.delegate = self
        finish.delegate = self
        groupFinish.delegate = self
        notebook.restoreNotes()
    }

    /// Drops what the review keeps for the copy at `path`: its notes and drafts, also those kept for the next
    /// launch, comparison, bases and the folds of UNVERSIONED and SYNCED FILES.
    ///
    /// Called when the user deletes the copy and before a new workspace is made at its path: a `ws-N`
    /// path is used again, and the new workspace must not inherit any of it.
    func forget(copyAt path: URL) {
        let key = PathKey.normalized(path)
        notebook.forget(copy: key)
        memory.forget(key)
        conflicts.conflictSessions[key] = nil
        drop(kept.filter { $0.key.copy == key })
    }

    /// Forgets what the review keeps for each folder `result` removed, as ``forget(copyAt:)`` does: a folder a
    /// stopped removal left keeps its notes and drafts.
    func forgetRemoved(_ result: RemovalResult) {
        for done in result.steps where !done.failed {
            switch done.step {
            case .remove(let folder, _, _), .dropStaleEntry(let folder): forget(copyAt: folder)
            default: continue
            }
        }
    }

    /// The services of the place's machine, serving its project.
    var services: ReviewServices? {
        guard let project else { return center?.services }
        return (project.services.screens?.review ?? center?.services)?.serving(project: project.project.root)
    }

    // MARK: - Derived

    /// True while the place Review shows is on a server that does not answer.
    var isPlaceOffline: Bool {
        guard let project else { return false }
        return project.isServerPlace && !project.placeLink.isLive
    }

    /// The branch workspaces merge into: the main checkout's.
    package var mainBranch: String {
        project?.main.branch ?? "HEAD"
    }

    package func name(of workspace: WorkspaceModel) -> String {
        project?.name(of: workspace) ?? workspace.name
    }

    /// The changed files shown split into tracked ones and the UNVERSIONED group.
    package var groups: ReviewFileGroups {
        ReviewFileGroups(files)
    }

    /// Every changed file of the target split as ``groups`` splits the shown ones: the panel's header counts
    /// the whole copy whatever project the panel picked.
    package var targetGroups: ReviewFileGroups {
        ReviewFileGroups(changes?.allFiles ?? [])
    }

    /// True when the target is a workspace merged into the main branch with nothing new since; never while a
    /// commit or another branch is shown, whose counts are their own.
    package var isTargetMerged: Bool {
        guard !comparison.isReadOnly else { return false }
        return target.map { !$0.isMain && $0.isMerged } ?? false
    }

    /// The running agent the notes on `workspace` are sent to, `nil` when there is none.
    package func agent(of workspace: WorkspaceModel) -> PaneModel? {
        runningAgent(of: workspace)
    }

    /// The running agent the target's notes are sent to, `nil` when there is none.
    ///
    /// A workspace's is the agent of its tab; your branch's is the agent of its tabs that had focus last.
    package var targetAgent: PaneModel? {
        target.flatMap(runningAgent(of:))
    }

    /// The running agents the target's notes can go to, in tab order, each by its title.
    package var sendAgents: [SendAgent] {
        guard let target, let project else { return [] }
        return runningAgents(of: target).map { SendAgent(pane: $0, label: project.reviewTabs.title(of: $0)) }
    }

    static func key(_ workspace: WorkspaceModel) -> String {
        PathKey.normalized(workspace.path)
    }

    // MARK: - Target

    /// Shows the changes of `workspace` in the Changes panel, the row of the workspace selected with its last tab.
    ///
    /// A workspace without tabs has nothing to bring forward: only the panel shows it.
    package func review(_ workspace: WorkspaceModel) {
        guard let project, project.repository.hasRepositories else { return }
        project.reviewTabs.bringForward(workspace)
        pick(workspace)
        project.windowMode.showChangesPanel()
    }

    /// Shows `file` of `workspace` in the preview tab, with the changes of the workspace in the Changes panel.
    package func review(_ workspace: WorkspaceModel, file: String) {
        guard let project, project.repository.hasRepositories else { return }
        leaveCommit(of: workspace)
        pick(workspace, branch: nil)
        project.windowMode.showChangesPanel()
        guard let changes else { return }
        open(file, of: changes, in: workspace)
        followed = workspace
    }

    /// Points the panel at `workspace` alone, as its target picker does: the tabs and the row of the sidebar stay.
    package func pick(_ workspace: WorkspaceModel) {
        pick(workspace, branch: target === workspace ? changes?.branch : nil)
    }

    func pick(_ workspace: WorkspaceModel, branch: ReviewedBranch?) {
        guard let project, project.repository.hasRepositories else { return }
        followed = project.shownCopy
        // A commit opened in the copy is what it shows until its chip's ×.
        let commit = memory.openCommits[Self.key(workspace)]
        show(changes(of: workspace, commit: commit, branch: commit == nil ? branch : nil))
    }

    /// Points the panel at the copy of the tab in front once another one comes forward, and at first at the target
    /// saved with the project; a target picked meanwhile stays until then.
    ///
    /// Does nothing while the panel is not on screen: it follows when it shows.
    package func followShownCopy() {
        guard let project, project.windowMode.isChangesPanelShown, project.repository.hasRepositories else { return }
        let copy = project.shownCopy
        guard changes == nil || followed !== copy else { return }
        let saved =
            changes == nil ? project.windowMode.reviewPosition.flatMap { project.workspace(at: $0.target) } : nil
        pick(saved ?? copy)
    }

    func returnToShownCopy() {
        guard let project, project.windowMode.isChangesPanelShown, target !== project.shownCopy else { return }
        pick(project.shownCopy)
    }

    /// Shows `changes` in the panel and reads them again.
    private func show(_ changes: ReviewChanges) {
        if let left = self.changes, left.branch != nil, left.copy === changes.copy, !changes.comparison.isReadOnly {
            changes.takeProjects(of: left)
        }
        if self.changes !== changes { self.changes = changes }
        forgetUnusedChanges()
        rememberPosition()
        changes.reload()
    }

    private func changes(
        of workspace: WorkspaceModel,
        commit: OpenCommit?,
        branch: ReviewedBranch? = nil
    ) -> ReviewChanges {
        let key = ReviewChangesKey(
            copy: Self.key(workspace),
            commit: commit.map { ReviewDiffTab.ShownCommit(hash: $0.commit.hash, parent: $0.parent) },
            branch: branch
        )
        if let known = kept[key], known.copy === workspace { return known }
        let made = ReviewChanges(copy: workspace, commit: commit, branch: branch, delegate: self)
        kept[key] = made
        return made
    }

    private func forgetUnusedChanges() {
        drop(kept.filter { $0.value !== changes && openPaths(of: $0.value).isEmpty && !$0.value.isKeptForItsNotes })
    }

    private func drop(_ dropped: [ReviewChangesKey: ReviewChanges]) {
        for (key, changes) in dropped {
            changes.stopReading()
            kept[key] = nil
        }
    }

    /// Saves the target with the project, for the next launch.
    private func rememberPosition() {
        guard let project, let target else { return }
        let position = ReviewPosition(target: target.path)
        guard project.windowMode.reviewPosition != position else { return }
        project.windowMode.reviewPosition = position
        app?.scheduleSave()
    }

    /// Reads the changes of the panel and of the tabs again.
    package func reload() {
        forgetUnusedChanges()
        for changes in kept.values { changes.reload() }
    }

    // MARK: - Diffs in tabs

    /// Shows the file at `path` of the panel's changes in the preview tab, the keyboard staying in the panel; `keeps`
    /// gives it a tab of its own.
    package func select(_ path: String, keeps: Bool = false) {
        guard let changes else { return }
        open(path, of: changes, keeps: keeps, takesKeyboard: false)
    }

    /// Shows the file at `path` of `changes` in the preview tab.
    ///
    /// - Parameters:
    ///   - path: The file's path from the copy's root.
    ///   - changes: The changes it is one of.
    ///   - keeps: Keeps the tab: the next file opens in another one.
    ///   - copy: The copy whose row the sidebar selects with the tab; `nil` for the one selected now.
    ///   - takesKeyboard: False to leave the keyboard in the list the file was picked in.
    package func open(
        _ path: String,
        of changes: ReviewChanges,
        keeps: Bool = false,
        in copy: WorkspaceModel? = nil,
        takesKeyboard: Bool = true
    ) {
        let content = diffTab(of: path, in: changes).content
        project?.reviewTabs.showDiff(content, keeps: keeps, in: copy, takesKeyboard: takesKeyboard)
        changes.open(path)
    }

    /// The changes the tab `diff` shows a file of; `nil` while nothing read them.
    package func changes(showing diff: ReviewDiffTab) -> ReviewChanges? {
        let key = ReviewChangesKey(copy: PathKey.normalized(diff.copy), commit: diff.commit, branch: diff.branch)
        guard let known = kept[key],
            project?.workspace(at: diff.copy) === known.copy
        else { return nil }
        return known
    }

    package func readChanges(for diff: ReviewDiffTab) -> ReviewChanges? {
        if let known = changes(showing: diff) { return known }
        guard diff.isOfOwnChanges, let workspace = project?.workspace(at: diff.copy) else { return nil }
        let made = changes(of: workspace, commit: nil)
        made.reload()
        return made
    }

    /// The folder of the copy the tab `diff` shows a file of, once git lists the copy no more: it went outside Drakkar.
    package func goneCopy(of diff: ReviewDiffTab) -> String? {
        guard let project, project.workspaceLayout != nil, project.workspace(at: diff.copy) == nil else { return nil }
        return diff.copy.lastPathComponent
    }

    /// The name of the copy whose file the diff in `tab` shows; `nil` for the one the sidebar selects with the tab.
    package func otherWorkspaceName(in tab: TabModel) -> String? {
        guard let diff = tab.reviewDiff, let copy = project?.workspace(at: diff.copy),
            copy !== project?.workspace(at: tab.workspacePath)
        else { return nil }
        return name(of: copy)
    }

    private func diffTab(of path: String, in changes: ReviewChanges) -> ReviewDiffTab {
        let commit = changes.openCommit.map { ReviewDiffTab.ShownCommit(hash: $0.commit.hash, parent: $0.parent) }
        return ReviewDiffTab(copy: changes.copy.path, path: path, commit: commit, branch: changes.branch)
    }

    func openPaths(of changes: ReviewChanges) -> Set<String> {
        Set((project?.diffsInTabs ?? []).filter { isOf($0, changes) }.map(\.path))
    }

    private func isOf(_ diff: ReviewDiffTab, _ changes: ReviewChanges) -> Bool {
        diff.branch == changes.branch && diff.commit == diffTab(of: diff.path, in: changes).commit
            && PathKey.normalized(diff.copy) == changes.key
    }

    /// The file of the panel's changes the tab in front shows: its row in CHANGED FILES is the selected one.
    package var selectedPath: String? {
        guard let changes, let diff = project?.diffInFront, isOf(diff, changes) else { return nil }
        return diff.path
    }

    // MARK: - Comparison

    /// True when ``compareBase`` is the target branch's own copy on origin: "vs" shows what is not pushed.
    package var comparesWithOwnRemote: Bool {
        guard let branch = target?.branch else { return false }
        return compareBase == "\(Self.remote)/\(branch)"
    }

    /// Shows the target's uncommitted changes or everything since its base; the copy keeps the choice
    /// until the project closes.
    package func compare(_ comparison: ReviewComparison) {
        guard let changes, comparison != changes.comparison, !comparison.isReadOnly,
            comparison == .uncommitted || changes.canCompareWithBase
        else { return }
        leaveBranch(of: changes, for: comparison)
    }

    func leaveBranch(of changes: ReviewChanges, for comparison: ReviewComparison) {
        if let branch = changes.branch, changes.showsProjects { memory.pickedProjects[changes.key] = branch.project }
        compare(changes.copy, comparison)
    }

    /// Compares the target with `base` from the base list, for its branch until the project closes;
    /// the found base forgets an earlier pick.
    package func pickBase(_ base: String) {
        guard let changes else { return }
        if let shown = changes.shownSlice { return pickBase(base, inProject: shown.project.prefix) }
        memory.pickedBases[Self.branchKey(changes.copy)] = base == changes.foundBase?.name ? nil : base
        if changes.branch != nil { return show(ReviewedBranch(name: base), besides: changes) }
        compare(changes.copy, .sinceBase)
    }

    func show(_ branch: ReviewedBranch, besides own: ReviewChanges) {
        memory.comparisons[own.key] = .sinceBase
        leaveCommit(of: own.copy)
        changes(of: own.copy, commit: nil, branch: branch).takeSides(of: own, showing: branch)
        pick(own.copy, branch: branch)
    }

    func branchEnded(_ changes: ReviewChanges, isGone: Bool) {
        guard self.changes === changes, let branch = changes.branch else { return }
        if isGone {
            let project = changes.places.first { $0.prefix == branch.project }
            let key = project.map { Self.branchKey(of: $0, branch: changes.folderBranch) }
            memory.pickedBases[key ?? Self.branchKey(changes.copy)] = nil
        }
        leaveBranch(of: changes, for: .sinceBase)
    }

    func compare(_ workspace: WorkspaceModel, _ comparison: ReviewComparison) {
        memory.comparisons[Self.key(workspace)] = comparison
        leaveCommit(of: workspace)
        let changes = changes(of: workspace, commit: nil)
        changes.comparison = comparison
        changes.clear()
        show(changes)
    }

    /// Closes the commit the panel shows in `workspace`; a tab of a file of it stays.
    func leaveCommit(of workspace: WorkspaceModel) {
        memory.openCommits[Self.key(workspace)] = nil
    }

    /// Picked bases follow the branch, not the folder; a detached copy keeps its own.
    static func branchKey(_ workspace: WorkspaceModel) -> String {
        workspace.branch ?? key(workspace)
    }

    nonisolated static func text(of data: Data) throws(UnreadableText) -> String {
        try NewFileDiff.text(of: data)
    }

    // MARK: - Files

    /// Splits file contents into lines as git counts them: no extra line after a final newline, no `\r`.
    nonisolated static func lines(of text: String) -> [String] {
        // The same split the block rollback checks the file on disk with.
        DiffDocument.lines(of: text)
    }

    // MARK: - Notices and dialogs

    /// The agent of a copy when it runs: started, not exited, its program found.
    ///
    /// A workspace has the agents of its tabs, your branch every agent of its panes; of those, the
    /// running one that had focus last. Return typed into an exited pane restarts the agent,
    /// so text is only sent to a running one.
    func runningAgent(of workspace: WorkspaceModel) -> PaneModel? {
        // `max` keeps the first of equals: before any focus, the first agent in tab order.
        runningAgents(of: workspace).max { $0.focusOrder < $1.focusOrder }
    }

    /// The running agents of a copy in tab order: a workspace's of its tabs, your branch's of all its panes.
    func runningAgents(of workspace: WorkspaceModel) -> [PaneModel] {
        guard let project else { return [] }
        let agents =
            workspace.isMain
            ? project.mainTabs.flatMap(\.orderedPanes).filter { $0.kind.isAgent }
            : project.tabs(for: workspace).compactMap(\.agentPane)
        return agents.filter { $0.command != nil && $0.exit == nil && $0.launch.unready == nil }
    }

    /// Closes the dialog shown as `generation`; a dialog opened since stays.
    ///
    /// - Returns: True when that dialog was still open.
    @discardableResult
    func closeDialog(ifStill generation: Int) -> Bool {
        guard dialogGeneration == generation else { return false }
        closeDialog()
        return true
    }

    /// Closes the open dialog without doing anything.
    package func closeDialog() {
        finish.stopMerge(ofDialog: dialogGeneration)
        dialog = nil
        dialogGeneration += 1
    }

    func show(_ dialog: ReviewDialog) {
        finish.stopMerge(ofDialog: dialogGeneration)
        self.dialog = dialog
        dialogGeneration += 1
    }

    /// True for the failure of a call to a server that does not answer.
    static func isOffline(_ error: any Error) -> Bool {
        if case HostError.offline = error { return true }
        return false
    }

    /// Merge of a workspace on `machine`, which does not answer: says why nothing runs, once per click.
    package func refuseMergeOffline(on machine: String) {
        notice = .mergeOffline(machine: machine)
    }
}

extension ReviewStore: ReviewNotebookDelegate {}

extension ReviewStore: ReviewConflictsDelegate {}

extension ReviewStore: ReviewFinishDelegate {}

extension ReviewStore: ReviewGroupFinishDelegate {}

/// What Review says of a place whose server does not answer.
package enum ReviewWording {
    /// `Can't merge: dev-1 is offline`.
    package static func mergeOffline(_ machine: String) -> String {
        "Can't merge: \(machine) is offline"
    }

    /// Why Merge waits.
    package static func mergeOfflineDetail(_ machine: String) -> String {
        "Merge and Push run on \(machine), so they wait for the connection. They are not queued."
    }
}

extension ReviewStore: ReviewChangesDelegate {}

private struct ReviewChangesKey: Hashable {
    var copy: String
    var commit: ReviewDiffTab.ShownCommit?
    var branch: ReviewedBranch?
}
