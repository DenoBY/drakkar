import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The Review mode of a project: the changes of one working copy, notes on its lines, and the ways a
/// workspace ends (merge, push, delete); changed files are rolled back, added to git or
/// deleted from CHANGED FILES.
///
/// One review per project; the target picker in its sidebar and View › Review point it at another copy.
@Observable
package final class ReviewStore {
    /// Lines of context around changes, as `git diff` gives by default.
    static let contextLines = 3
    /// Untracked files larger than this are listed without their lines.
    nonisolated static let largestUntrackedFile = 2_000_000

    /// The working copy being reviewed.
    package private(set) var target: WorkspaceModel?
    /// Every changed file read for the target: of all its projects in a copy of several repositories.
    package private(set) var targetFiles: [ReviewFile] = []
    package internal(set) var isLoading = false
    /// Why the changes could not be read.
    package internal(set) var loadError: String?
    /// What was read of each project of a target of a folder of several repositories, in the target's order;
    /// empty for a copy of one repository.
    package internal(set) var projects: [ReviewProjectSlice] = []
    package internal(set) var selection: ReviewSelection?
    /// The target's changed agent files (SYNCED FILES under CHANGED FILES), with what the base did to the
    /// same files; empty for the main checkout and for copies whose agent files are not synced.
    package internal(set) var agentFiles = ReviewAgentFiles()
    /// Diffs and lines of ``agentFiles``, by path.
    @ObservationIgnored var agentDiffs: [String: (diff: FileDiff, lines: [String]?)] = [:]
    /// Branch, upstream and commits of the target.
    package private(set) var targetFacts: CopyFacts?
    package internal(set) var dialog: ReviewDialog? {
        // This Mac's host keeps a workspace a dialog is open about from a Delete it runs at an agent's end of turn.
        didSet {
            let before = oldValue.flatMap { Self.subject(of: $0) }
            if openDialog?.workspace !== before?.workspace || openDialog?.name != before?.name {
                app?.tellDialogs()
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
    /// The open UNVERSIONED groups of CHANGED FILES per copy key (``ReviewTreeRow/unversionedGroup``), kept
    /// while Drakkar runs; a group never opened starts closed.
    private var unversionedFolds: [String: Set<String>] = [:]
    /// SYNCED FILES, open or closed per copy.
    private var agentFilesFolds = CopyFolds()
    /// What the changes shown, or being read, are compared with.
    package internal(set) var comparison: ReviewComparison = .uncommitted
    /// The base found for the target's branch; `nil` until it is read, or when the branch has none.
    package internal(set) var foundBase: ReviewBase?
    /// Commits of the target since it left ``compareBase``; 0 outside "vs".
    package internal(set) var commitsAhead = 0
    /// Why Merge of the target cannot run now, as its last read found.
    ///
    /// Its parent workspace holds uncommitted changes; the footer and its menu say so before the dialog opens.
    package internal(set) var targetMergeRefusal: MergeRefusal?
    /// What the last Merge of each workspace of several repositories put in, by ``key(_:)``: `api → main, web →
    /// main`; the footer says it while no project has commits again.
    var mergedGroups: [String: String] = [:]
    /// The conflict that stopped the last Merge of each workspace of several repositories, by ``key(_:)``.
    var groupConflicts: [String: ConflictFacts] = [:]
    /// Bases picked in the base list, by branch; they last until the project closes.
    var pickedBases: [String: String] = [:]
    /// The project picked in the header of each copy of several repositories, by ``key(_:)``: its prefix.
    ///
    /// A copy not in it shows all its projects; a pick lasts until the project closes.
    var pickedProjects: [String: String] = [:]
    /// The comparison chosen per copy, by ``key(_:)``; a copy not in it starts from
    /// ``ReviewComparison/initial(isMain:)``.
    @ObservationIgnored var comparisons: [String: ReviewComparison] = [:]
    /// Bases found per copy, so the switch shows at once when the review comes back to it.
    @ObservationIgnored var foundBases: [String: ReviewBase] = [:]
    /// The commit each copy shows instead of its changes, by ``key(_:)``, with the file last shown in it; it stays
    /// until the × of its chip or the project closes.
    @ObservationIgnored var openCommits: [String: OpenCommit] = [:]
    /// The commit whose changes ``files`` hold: a reload while it is shown has nothing new to read.
    @ObservationIgnored var commitRead: String?
    /// Notes on commits, by ``commitKey(_:_:)``: apart from the copy's own, whose line numbers are another
    /// file's; never kept between launches.
    var commitNotes: [String: [LineNote]] = [:]
    /// Drafts on the files of commits, by ``commitKey(_:_:)`` and file, as ``draftPlaces`` and ``draftTexts`` are.
    var commitDraftPlaces: [String: [String: NoteDraft.Place]] = [:]
    @ObservationIgnored var commitDraftTexts: [String: [String: String]] = [:]

    @ObservationIgnored package private(set) weak var project: ProjectStore?
    @ObservationIgnored weak var center: ReviewCenter?
    /// The app the project is open in, as its center tells.
    @ObservationIgnored weak let app: AppStore?
    var notesByCopy: [String: [LineNote]] = [:]
    /// Where the drafts of each copy are, by file; their text is apart, so typing does not redraw Review.
    var draftPlaces: [String: [String: NoteDraft.Place]] = [:]
    @ObservationIgnored var draftTexts: [String: [String: String]] = [:]
    /// The read of the notes and drafts kept from the last launch.
    @ObservationIgnored var notesRestore: Task<Void, Never>?
    /// True once the kept notes are in, or when nothing keeps them.
    @ObservationIgnored var notesRestored = false
    /// Copies forgotten while the kept notes were read: their kept notes are not taken.
    @ObservationIgnored var forgottenBeforeRestore: Set<String> = []
    /// Notes or drafts changed while the kept ones were read, to be kept once they are in.
    @ObservationIgnored var notesChangedBeforeRestore = false
    /// The notes and drafts as the host keeps them, as far as this store knows: the next change goes from them.
    @ObservationIgnored var keptNotes: [String: CopyReviewNotes] = [:]
    /// What the server of the place last kept while the notes wait on this Mac for it to answer; `nil` while they go
    /// to it as they change.
    @ObservationIgnored var heldBase: [String: CopyReviewNotes]?
    /// The notes Send gave agents while the place's server did not answer: they wait in the agent's pane and go
    /// to it once the server answers again.
    var waitingNotes: [WaitingReviewNotes] = []
    @ObservationIgnored private var diffs: [String: FileDiff] = [:]
    /// Lines of files read for the diff, by path: new files, the selected file and files with notes.
    @ObservationIgnored var fileLines: [String: [String]] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var selectTask: Task<Void, Never>?
    /// The file picked last while its lines are still being read: ``selection`` shows the one before.
    @ObservationIgnored private var pickedFile: String?
    /// The file last selected in each copy the review left, by ``key(_:)``.
    @ObservationIgnored private var lastFiles: [String: String] = [:]
    /// A file asked for while the target stays the same; the next load selects it.
    @ObservationIgnored private var requestedFile: String?
    /// Workspaces their own agent deleted with `delete_workspace`, or merged with `delete`, which this Mac's host
    /// deletes once that agent's turn ends, by the id of the agent's pane: what the window knew at the ask.
    @ObservationIgnored var deferredInHost: [String: DeferredInHost] = [:]
    /// The Deletes an agent asked for that this Mac's host runs now, by the id the host's ask before their folders go
    /// carries.
    @ObservationIgnored var deletingInHost: [UUID: DeletingInHost] = [:]
    /// The ids of every Delete this review asked this Mac's host to run now, over or not: an ask or an end with another
    /// id is another client's Delete.
    @ObservationIgnored var askedInHost: Set<UUID> = []
    /// The merge this Mac's host runs for the Merge dialog shown as `dialog`, by the id its stop names: closing that
    /// dialog stops it up to right before git.
    @ObservationIgnored var mergingInHost: (dialog: Int, id: UUID)?
    /// The Deletes asked of this Mac's host whose answer was lost, by their id: the end the host tells shows how they
    /// went.
    @ObservationIgnored var unknownInHost: [UUID: DeletingInHost] = [:]
    /// The folders whose tabs the window retired for another client's Delete, under its trash batch: they get their
    /// agents back if the workspace stays.
    @ObservationIgnored var retiredForOthers: [OthersDelete: (batch: UUID, folders: [URL])] = [:]
    /// The Conflicts dialog of each workspace as it was last shown, by ``key(_:)``: Close keeps what was
    /// resolved, and Resolve… opens it again; the synced files' choices live only here.
    @ObservationIgnored var conflictSessions: [String: ConflictsFacts] = [:]

    static let log = DrakkarLog(.git)
    /// The remote whose default branch and branch copies are the found bases.
    static let remote = "origin"

    init(project: ProjectStore, center: ReviewCenter) {
        self.project = project
        self.center = center
        app = center.app
        noticeRelay = NoticeRelay { [weak project] notice in project?.post(.review(notice), category: .gitReview) }
        project.review = self
        restoreNotes()
    }

    /// Drops what the review keeps for the copy at `path`: its notes and drafts, also those kept for the next
    /// launch, comparison, bases, last file and the folds of UNVERSIONED and SYNCED FILES.
    ///
    /// Called when the user deletes the copy and before a new workspace is made at its path: a `ws-N`
    /// path is used again, and the new workspace must not inherit any of it.
    func forget(copyAt path: URL) {
        let key = PathKey.normalized(path)
        if notesByCopy[key] != nil { notesByCopy[key] = nil }
        if draftPlaces[key] != nil { draftPlaces[key] = nil }
        draftTexts[key] = nil
        forgetKeptNotes(ofCopy: key)
        // A detached copy's picked base is kept by its path.
        if pickedBases[key] != nil { pickedBases[key] = nil }
        if pickedProjects[key] != nil { pickedProjects[key] = nil }
        if unversionedFolds[key] != nil { unversionedFolds[key] = nil }
        var agentFolds = agentFilesFolds
        agentFolds.forget(key)
        if agentFolds != agentFilesFolds { agentFilesFolds = agentFolds }
        comparisons[key] = nil
        foundBases[key] = nil
        lastFiles[key] = nil
        conflictSessions[key] = nil
        openCommits[key] = nil
        let commits = Self.commitKeyPrefix(of: key)
        commitNotes = commitNotes.filter { !$0.key.hasPrefix(commits) }
        commitDraftPlaces = commitDraftPlaces.filter { !$0.key.hasPrefix(commits) }
        commitDraftTexts = commitDraftTexts.filter { !$0.key.hasPrefix(commits) }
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
        return (project.placeScreens?.review ?? center?.services)?.serving(project: project.project.root)
    }

    // MARK: - Derived

    /// The branch workspaces merge into: the main checkout's.
    package var mainBranch: String {
        project?.main.branch ?? "HEAD"
    }

    /// The name Review shows for a copy: the branch of the main checkout, a workspace's own name.
    package func name(of workspace: WorkspaceModel) -> String {
        workspace.isMain ? (project?.mainName ?? workspace.name) : workspace.name
    }

    /// Notes on what Review shows, in the order they were written: the target's changes, or the commit it shows.
    package var notes: [LineNote] {
        guard let target else { return [] }
        guard let commit = comparison.commit else { return notes(of: target) }
        return commitNotes[Self.commitKey(target, commit.hash)] ?? []
    }

    /// Notes on a working copy.
    package func notes(of workspace: WorkspaceModel) -> [LineNote] {
        notesByCopy[Self.key(workspace)] ?? []
    }

    /// Notes on a file of the target.
    package func notes(inFile path: String) -> [LineNote] {
        notes.filter { $0.note.path == path }
    }

    /// The changed files Review shows: the target's, or in a copy of several repositories those of the project
    /// picked in the header.
    package var files: [ReviewFile] {
        guard let prefix = shownProject else { return targetFiles }
        return targetFiles.filter { $0.projectPrefix == prefix }
    }

    /// The changed files shown split into tracked ones and the UNVERSIONED group.
    package var groups: ReviewFileGroups {
        ReviewFileGroups(files)
    }

    /// Every changed file of the target split as ``groups`` splits the shown ones: the target chip counts the
    /// whole copy whatever project the header picked.
    package var targetGroups: ReviewFileGroups {
        ReviewFileGroups(targetFiles)
    }

    /// The target's UNVERSIONED groups that show their files (``ReviewTreeRow/unversionedGroup``).
    package var openUnversioned: Set<String> {
        target.flatMap { unversionedFolds[Self.key($0)] } ?? []
    }

    /// Opens or closes the target's UNVERSIONED group `group`: the prefix of the project picked among several,
    /// else empty; the copy keeps it while Drakkar runs.
    package func setUnversionedOpen(_ isOpen: Bool, group: String = "") {
        guard let target, openUnversioned.contains(group) != isOpen else { return }
        let key = Self.key(target)
        if isOpen {
            unversionedFolds[key, default: []].insert(group)
        } else {
            unversionedFolds[key]?.remove(group)
        }
    }

    /// The UNVERSIONED group the untracked `file` is in, as ``openUnversioned`` names it: of the project picked
    /// among several, else the one group of the copy.
    private func unversionedGroup(of file: ReviewFile) -> String {
        shownProject != nil ? file.projectPrefix : ""
    }

    /// True when SYNCED FILES lists its files: opened by the user, or the target's only changes, with no
    /// CHANGED FILES to show instead (then the section does not fold).
    package var isAgentFilesOpen: Bool {
        guard let target else { return false }
        // The fold first: read on every render, so a fold made while it is forced open still redraws.
        return agentFilesFolds.isOpen(in: Self.key(target)) || changedFiles.isEmpty
    }

    /// Opens or closes the target's SYNCED FILES; the copy keeps it while Drakkar runs.
    package func setAgentFilesOpen(_ isOpen: Bool) {
        guard let target else { return }
        agentFilesFolds.set(isOpen, in: Self.key(target))
    }

    /// The files CHANGED FILES shows, in its order: the untracked ones only while their group is open.
    package var shownFiles: [ReviewFile] {
        let open = openUnversioned
        return files.filter { $0.kind != .untracked || open.contains(unversionedGroup(of: $0)) }
    }

    /// The file `offset` places from `path` among the shown files (next or previous file), `nil` past an end.
    package func file(_ offset: Int, from path: String) -> String? {
        let shown = shownFiles
        guard let index = shown.firstIndex(where: { $0.path == path }), shown.indices.contains(index + offset)
        else { return nil }
        return shown[index + offset].path
    }

    /// The notes shown as one markdown message, `nil` without notes; those on a commit say which commit their line
    /// numbers are of.
    package var notesMarkdown: String? {
        guard let commit = comparison.commit else { return ReviewMarkdown.render(notes) }
        let title = ReviewMarkdown.commitTitle(hash: GitText.short(commit.hash), subject: commit.subject)
        return ReviewMarkdown.render(notes, title: title)
    }

    /// True when the target is a workspace merged into the main branch with nothing new since; never while a
    /// commit is shown, whose counts are its own.
    package var isTargetMerged: Bool {
        guard comparison.commit == nil else { return false }
        return target.map { !$0.isMain && $0.isMerged } ?? false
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
        return runningAgents(of: target).map { SendAgent(pane: $0, label: project.tabState.title(of: $0)) }
    }

    static func key(_ workspace: WorkspaceModel) -> String {
        PathKey.normalized(workspace.path)
    }

    // MARK: - Target

    /// Shows the changes of `workspace` in the Review mode, switching the window to it.
    package func review(_ workspace: WorkspaceModel) {
        guard let project, project.repository.hasRepositories else { return }
        pick(workspace)
        project.viewState.show(.review)
    }

    /// Shows `file` of `workspace` in the Review mode; the requested file wins over the one the copy left selected.
    ///
    /// A file without changes is not in the list: the review then keeps its own choice.
    package func review(_ workspace: WorkspaceModel, file: String) {
        guard let project, project.repository.hasRepositories else { return }
        if target === workspace, targetFiles.contains(where: { $0.path == file }) || agentFiles.file(file) != nil {
            select(file)
            review(workspace)
            return
        }
        lastFiles[Self.key(workspace)] = file
        pick(workspace)
        // Set after `pick`, which drops a file asked for in the copy it leaves.
        requestedFile = file
        project.viewState.show(.review)
    }

    /// Points the review at `workspace` without changing the mode: the target picker of the sidebar.
    ///
    /// Each copy keeps its notes and the file selected in it, so coming back to a copy shows that file.
    package func pick(_ workspace: WorkspaceModel) {
        guard let project, project.repository.hasRepositories else { return }
        if target !== workspace {
            keepShownFile()
            target = workspace
            requestedFile = nil
            pickedFile = nil
            targetFiles = []
            selection = nil
            targetFacts = nil
            projects = []
            loadError = nil
            diffs = [:]
            fileLines = [:]
            if agentFiles != ReviewAgentFiles() { agentFiles = ReviewAgentFiles() }
            agentDiffs = [:]
            let key = Self.key(workspace)
            foundBase = foundBases[key]
            // A commit opened in the copy is what it shows until its chip's ×.
            comparison =
                openCommits[key].map { .commit($0.commit) } ?? comparisons[key] ?? .initial(kind: workspace.kind)
            commitRead = nil
            commitsAhead = 0
        }
        rememberPosition(file: pickedFile ?? selection?.file.path ?? lastFile(of: workspace))
        reload()
    }

    /// Keeps the file shown, or being read, as the one the target's view comes back to: its changes', or the
    /// commit's it shows.
    func keepShownFile() {
        guard let target, let path = pickedFile ?? selection?.file.path else { return }
        let key = Self.key(target)
        if comparison.commit != nil { openCommits[key]?.file = path } else { lastFiles[key] = path }
    }

    /// The file the view of `workspace` shown now comes back to: the one last shown in its changes, or in the
    /// commit it shows.
    func lastFile(of workspace: WorkspaceModel) -> String? {
        let key = Self.key(workspace)
        return comparison.commit != nil ? openCommits[key]?.file : lastFiles[key]
    }

    /// Asks the view of the target that is read next to show `file` first.
    func request(_ file: String?) {
        requestedFile = file
    }

    /// Drops the changes shown, as another comparison or commit is read in their place.
    func clearShown() {
        selectTask?.cancel()
        targetFiles = []
        selection = nil
        pickedFile = nil
        diffs = [:]
        fileLines = [:]
        commitsAhead = 0
        commitRead = nil
    }

    /// Shows what the review showed before: the copy and file saved with the project, or your branch.
    ///
    /// Does nothing once a target is set.
    package func resume() {
        guard let project, target == nil, project.repository.hasRepositories else { return }
        let saved = project.viewState.reviewPosition
        guard let saved, let workspace = project.workspace(at: saved.target) else {
            pick(project.main)
            return
        }
        if let file = saved.file { lastFiles[Self.key(workspace)] = file }
        pick(workspace)
    }

    /// Saves the target and its file with the project, for the next launch; a commit's file is not: the commit
    /// does not outlive the project.
    private func rememberPosition(file: String?) {
        guard let project, let target, comparison.commit == nil else { return }
        let position = ReviewPosition(target: target.path, file: file)
        guard project.viewState.reviewPosition != position else { return }
        project.viewState.reviewPosition = position
        app?.scheduleSave()
    }

    /// Reads the target's changes again, keeping the selected file when it is still changed.
    package func reload() {
        guard let target else { return }
        if let commit = comparison.commit {
            // A commit does not change: once read, it has nothing new for a reload.
            guard commitRead != commit.hash else { return }
            loadTask?.cancel()
            isLoading = true
            loadTask = Task { [weak self] in await self?.loadCommit(commit, of: target) }
            return
        }
        loadTask?.cancel()
        isLoading = true
        // A copy of a folder of several repositories is read a project at a time.
        let places = project?.projects(of: target) ?? []
        loadTask = Task { [weak self] in
            if places.isEmpty { await self?.load(target) } else { await self?.loadProjects(target, places) }
        }
    }

    // MARK: - Comparison

    /// The base "vs" compares the target with: the one picked in the base list, else the found one;
    /// `nil` when there is none, and the review shows only uncommitted changes.
    ///
    /// A copy of several repositories has one only while Review shows a single project: that project's.
    package var compareBase: String? {
        guard let target else { return nil }
        guard targetProjects.isEmpty else { return shownSlice?.compareBase }
        return pickedBases[Self.branchKey(target)] ?? foundBase?.name
    }

    /// True when ``compareBase`` is the target branch's own copy on origin: "vs" shows what is not pushed.
    package var comparesWithOwnRemote: Bool {
        guard let branch = target?.branch else { return false }
        return compareBase == "\(Self.remote)/\(branch)"
    }

    /// Shows the target's uncommitted changes or everything since its base; the copy keeps the choice
    /// until the project closes.
    package func compare(_ comparison: ReviewComparison) {
        guard let target, comparison != self.comparison, comparison.commit == nil,
            comparison == .uncommitted || canCompareWithBase
        else { return }
        leaveCommit()
        comparisons[Self.key(target)] = comparison
        self.comparison = comparison
        readAgain()
    }

    /// Compares the target with `base` from the base list, for its branch until the project closes;
    /// the found base forgets an earlier pick.
    package func pickBase(_ base: String) {
        guard let target else { return }
        if let shown = shownSlice { return pickBase(base, inProject: shown.project.prefix) }
        let branch = Self.branchKey(target)
        pickedBases[branch] = base == foundBase?.name ? nil : base
        leaveCommit()
        comparisons[Self.key(target)] = .sinceBase
        comparison = .sinceBase
        readAgain()
    }

    /// Drops the changes shown and reads them again for another comparison, keeping the selected file.
    func readAgain() {
        guard target != nil else { return }
        keepShownFile()
        clearShown()
        reload()
    }

    /// Closes the commit the target shows, its file kept nowhere, before another comparison takes its place.
    func leaveCommit() {
        guard let target, comparison.commit != nil else { return }
        openCommits[Self.key(target)] = nil
        clearShown()
    }

    /// Picked bases follow the branch, not the folder; a detached copy keeps its own.
    static func branchKey(_ workspace: WorkspaceModel) -> String {
        workspace.branch ?? key(workspace)
    }

    /// Switches to the tab of the target's agent (the status link in the header).
    ///
    /// For your branch it is the tab of the agent notes go to, or the last main tab without one.
    package func openAgentTab() {
        guard let project, let target else { return }
        guard target.isMain, let pane = targetAgent, let tab = project.tab(of: pane) else {
            project.tabState.open(target)
            return
        }
        tab.focusedPaneID = pane.id
        project.tabState.activate(tab)
    }

    private func load(_ workspace: WorkspaceModel) async {
        guard let project else { return }
        let git = project.services.git
        let key = Self.key(workspace)
        // The notes kept from the last launch are checked against the files this load reads.
        await notesReady()
        do {
            var facts = try await copyFacts(of: workspace, base: mainBranch)
            // Worktrees nested in the copy show up as untracked folders; they are not its work.
            let nested = project.watch.nested(in: workspace.path)
            facts.status = facts.status.excluding(nested: nested)
            let base = await findBase(of: workspace, branch: facts.branch)
            let compared = pickedBases[Self.branchKey(workspace)] ?? base?.name
            let comparison =
                compared == nil ? .uncommitted : (comparisons[key] ?? .initial(kind: workspace.kind))
            let diffBase = comparison == .sinceBase ? compared : nil
            let target: DiffTarget = diffBase.map { .sinceMergeBase(base: $0) } ?? .workingTree
            var found = try await git.diff(target, paths: [], contextLines: Self.contextLines, in: workspace.path)
            var ahead = 0
            if let diffBase { ahead = try await git.commitCount("\(diffBase)..HEAD", in: workspace.path) }
            let into = project.mergeTarget(of: workspace)
            // Unread counts as clean: the dialog reads the parent again before merging.
            let parentUncommitted = into.isParent ? (try? await uncommittedCount(in: into)) ?? 0 : 0
            // Lines of new files are read once here; selecting one later does not read it again.
            var lines: [String: [String]] = [:]
            for change in facts.status.changes where change.kind == .untracked && !NoisePaths.isNoise(change.path) {
                // A newer read replaced this one: the rest of the new files are its to read.
                guard !Task.isCancelled else { return }
                let untracked = await untrackedDiff(change.path, in: workspace.path)
                found.append(untracked.diff)
                lines[change.path] = untracked.lines
            }
            var agent: AgentFilesRead?
            // SYNCED FILES is a workspace's: an agent's copy carries its files with its merge, unlisted.
            if workspace.syncsAgentFiles, project.workspaces.contains(where: { $0 === workspace }) {
                agent = await readAgentFiles(of: workspace)
            }
            let noted = await readNotedFiles(in: workspace, found: found, read: lines, agent: agent)
            lines.merge(noted.lines) { read, _ in read }
            let keptForNotes = keptForNotes(of: workspace, found: found, agent: agent, unreadable: noted.unreadable)
            found += keptForNotes
            let anchored = await anchoredNotes(of: workspace, found: found, lines: lines, agent: agent)
            // Re-check after await: the target picker or View › Review may have pointed the review elsewhere.
            guard !Task.isCancelled, self.target === workspace else { return }
            foundBases[key] = base
            foundBase = base
            self.comparison = comparison
            commitsAhead = ahead
            targetMergeRefusal = refusal(into: into, uncommitted: parentUncommitted)
            if agent != nil || agentFiles != ReviewAgentFiles() { take(agent) }
            // Before the files show: the diff puts each note under the line it moved to.
            take(anchored, of: workspace)
            apply(found, lines: lines, facts: facts, keptForNotes: Set(keptForNotes.map(\.change.path)))
        } catch {
            guard !Task.isCancelled, self.target === workspace else { return }
            if !files.isEmpty, isPlaceOffline || Self.isOffline(error) {
                // The server does not answer: Review keeps the last known changes until it does.
                isLoading = false
                return
            }
            Self.log.error("Review failed to read changes", error: error)
            loadError = ErrorText.of(error)
            isLoading = false
        }
    }

    /// Shows what a load read; `facts` is `nil` for a copy of several repositories, whose projects keep theirs.
    func apply(_ found: [FileDiff], lines: [String: [String]], facts: CopyFacts?, keptForNotes: Set<String>) {
        diffs = Dictionary(found.map { ($0.change.path, $0) }, uniquingKeysWith: { first, _ in first })
        fileLines = lines
        let projects = targetProjects
        targetFiles = ReviewTree.ordered(
            found.map { diff in
                var file = ReviewFile(diff)
                file.isKeptForNotes = keptForNotes.contains(file.path)
                file.projectPrefix = CopyProject.project(of: file.path, in: projects)?.prefix ?? ""
                return file
            },
            projects: targetTreeProjects
        )
        targetFacts = facts
        loadError = nil
        isLoading = false
        let requested = requestedFile
        // A file asked for in another project than the one picked shows with its project.
        if let requested, let file = targetFiles.first(where: { $0.path == requested }) { showProject(of: file) }
        let wanted = requested ?? pickedFile ?? selection?.file.path ?? target.flatMap(lastFile(of:))
        requestedFile = nil
        // A closed UNVERSIONED group or SYNCED FILES is opened only by a pick: a reload, a launch or a return
        // to the copy shows a tracked file, and a copy with only untracked files shows none.
        let open = openUnversioned
        let shown = { (file: ReviewFile) in
            file.path == requested || file.kind != .untracked || open.contains(self.unversionedGroup(of: file))
        }
        let keep = wanted.flatMap { path in files.first { $0.path == path } }.flatMap { shown($0) ? $0 : nil }
        let agentWanted = agentFiles.file(wanted).flatMap { isAgentFilesOpen || $0.path == requested ? $0 : nil }
        let agentFirst = isAgentFilesOpen ? agentFiles.firstUnless(files.contains(where: shown)) : nil
        if keep == nil, let agentFile = agentWanted ?? agentFirst {
            if agentFile.path == requested { setAgentFilesOpen(true) }
            showAgentFile(agentFile.path)
        } else if let file = keep ?? files.first(where: shown) {
            show(file.path, opensGroup: file.path == requested)
        } else {
            pickedFile = nil
            selection = nil
        }
    }

    /// The diff of a new file git does not track yet, every line added, and its lines.
    func untrackedDiff(_ path: String, in folder: URL) async -> (diff: FileDiff, lines: [String]?) {
        let change = FileChange(path: path, kind: .untracked)
        let file = folder.appending(path: path)
        let data: Data?
        do {
            // Sized first: a large file is listed without its lines and need not be read at all.
            if let size = try await services?.fileSize(file), size > Self.largestUntrackedFile {
                return (FileDiff(change: change, hunks: [], unreadable: .tooLarge(bytes: size)), nil)
            }
            data = try await services?.readFile(file)
        } catch {
            Self.log.error("Reading a new file failed", error: error)
            data = nil
        }
        // Gone or unreadable since git listed it: no lines, and no reason to give.
        guard let data else { return (FileDiff(change: change, hunks: []), nil) }
        let lines: [String]
        do {
            lines = Self.lines(of: try Self.text(of: data))
        } catch {
            return (FileDiff(change: change, hunks: [], unreadable: error), nil)
        }
        guard !lines.isEmpty else { return (FileDiff(change: change, hunks: []), lines) }
        let hunk = Hunk(
            oldStart: 0,
            oldCount: 0,
            newStart: 1,
            newCount: lines.count,
            header: "",
            lines: lines.enumerated().map { DiffLine(kind: .added, text: $1, oldNumber: nil, newNumber: $0 + 1) }
        )
        return (FileDiff(change: change, hunks: [hunk]), lines)
    }

    /// Decodes a new file for its diff, or says why it has no lines: larger than Review reads (it may
    /// have grown since it was measured), a NUL byte, or not UTF-8.
    nonisolated static func text(of data: Data) throws(UnreadableText) -> String {
        if data.count > largestUntrackedFile { throw .tooLarge(bytes: data.count) }
        if data.contains(0) { throw .binary }
        guard let text = String(data: data, encoding: .utf8) else { throw .notUTF8 }
        return text
    }

    // MARK: - Files

    /// Shows the diff of a changed file; an untracked one opens the UNVERSIONED group and an agent file
    /// SYNCED FILES, as a link or a note leading to it does.
    package func select(_ path: String) {
        if let file = targetFiles.first(where: { $0.path == path }) { showProject(of: file) }
        if !files.contains(where: { $0.path == path }), agentFiles.file(path) != nil {
            setAgentFilesOpen(true)
            showAgentFile(path)
            return
        }
        show(path, opensGroup: true)
    }

    /// Shows the first file of the list when the file shown left it, as another project was picked; a synced file
    /// stays.
    func keepSelectionShown() {
        guard let path = pickedFile ?? selection?.file.path, !files.contains(where: { $0.path == path }),
            agentFiles.file(path) == nil
        else { return }
        let open = openUnversioned
        if let file = files.first(where: { $0.kind != .untracked || open.contains(unversionedGroup(of: $0)) }) {
            show(file.path, opensGroup: false)
            return
        }
        selectTask?.cancel()
        pickedFile = nil
        selection = nil
    }

    private func show(_ path: String, opensGroup: Bool) {
        guard let file = files.first(where: { $0.path == path }), let diff = diffs[path], let target else { return }
        if opensGroup, file.kind == .untracked { setUnversionedOpen(true, group: unversionedGroup(of: file)) }
        selectTask?.cancel()
        rememberPosition(file: path)
        let commit = comparison.commit
        if commit != nil { openCommits[Self.key(target)]?.file = path }
        let showsPictures = Self.showsPictures(file)
        if !showsPictures, let cached = fileLines[path] ?? (file.kind == .deleted ? [] : nil) {
            pickedFile = nil
            selection = ReviewSelection(file: file, diff: diff, newFileLines: cached, commit: commit?.hash)
            return
        }
        // A load ending before the lines are read keeps this file, not the one still shown.
        pickedFile = path
        selectTask = Task { [weak self] in
            guard let self else { return }
            let isText = file.unreadable == nil
            let lines =
                if let commit {
                    await self.commitLines(path, of: commit, in: target, isText: isText)
                } else {
                    await self.readLines(path, in: target.path, isText: isText)
                }
            let pictures = showsPictures ? await self.readPictures(of: file, in: target, commit: commit) : nil
            // Re-check after await: another file, copy or commit may have been picked meanwhile.
            guard !Task.isCancelled, self.target === target, self.comparison.commit == commit,
                self.files.contains(file)
            else { return }
            self.pickedFile = nil
            if let lines { self.fileLines[path] = lines }
            self.selection = ReviewSelection(
                file: file,
                diff: diff,
                newFileLines: lines,
                commit: commit?.hash,
                pictures: pictures
            )
        }
    }

    /// Shows the diff of a changed agent file: its lines were read with the list.
    ///
    /// An unreadable one has none, so the diff empties rather than keep the file shown before.
    private func showAgentFile(_ path: String) {
        guard let file = agentFiles.file(path) else { return }
        let read = agentDiffs[path]
        guard read != nil || agentFiles.unreadable.contains(path) else { return }
        selectTask?.cancel()
        rememberPosition(file: path)
        pickedFile = nil
        selection = read.map { ReviewSelection(file: file, diff: $0.diff, newFileLines: $0.lines) }
    }

    func readLines(_ path: String, in folder: URL, isText: Bool) async -> [String]? {
        guard isText else { return nil }
        do {
            guard let data = try await services?.readFile(folder.appending(path: path)) else { return nil }
            return await Self.utf8Lines(of: data)
        } catch {
            Self.log.error("Review failed to read a file", error: error)
            return nil
        }
    }

    /// The lines of UTF-8 file contents, `nil` when they are not UTF-8; decoded off the main actor.
    @concurrent
    private nonisolated static func utf8Lines(of data: Data) async -> [String]? {
        String(data: data, encoding: .utf8).map(lines(of:))
    }

    /// Splits file contents into lines as git counts them: no extra line after a final newline, no `\r`.
    nonisolated static func lines(of text: String) -> [String] {
        // The same split the block rollback checks the file on disk with.
        DiffDocument.lines(of: text)
    }

    // MARK: - Notes

    /// Adds a note on a line of the target.
    ///
    /// - Parameters:
    ///   - path: File of the line.
    ///   - line: Line number: in the new file, or in the old one for a removed line.
    ///   - onRemovedLine: True for a removed line.
    ///   - code: Text of the line, quoted in the markdown.
    ///   - text: The note.
    /// - Returns: The note, `nil` when the text is empty or nothing is reviewed.
    @discardableResult
    package func addNote(path: String, line: Int, onRemovedLine: Bool, code: String, text: String) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, !trimmed.isEmpty else { return nil }
        let note = LineNote(
            note: ReviewNote(path: path, line: line, code: code, text: trimmed, isOnRemovedLine: onRemovedLine),
            onRemovedLine: onRemovedLine
        )
        changeNotes { $0.append(note) }
        return note
    }

    /// Adds a note on a range of lines of the target, sent with its rows quoted.
    ///
    /// - Parameters:
    ///   - excerpt: The picked rows; the note covers their new-file lines.
    ///   - block: The rows as they go out, from ``DiffExcerpt/block(asDiff:newFileLines:)``.
    ///   - rowLine: The last picked row, where the note shows: its old number when it is removed.
    ///   - onRemovedLine: True when that row is removed.
    ///   - text: The note.
    /// - Returns: The note, `nil` when the text is empty, no rows are picked or nothing is reviewed.
    @discardableResult
    package func addRangeNote(
        _ excerpt: DiffExcerpt,
        block: String,
        rowLine: Int,
        onRemovedLine: Bool,
        text: String
    ) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, let lines = excerpt.lines, !trimmed.isEmpty else { return nil }
        let note = LineNote(
            note: ReviewNote(
                path: excerpt.path,
                line: lines.lowerBound,
                code: "",
                text: trimmed,
                endLine: lines.upperBound,
                block: block
            ),
            onRemovedLine: onRemovedLine,
            rowLine: rowLine,
            rows: excerpt.rows
        )
        changeNotes { $0.append(note) }
        return note
    }

    /// Adds back a note that was sent or cleared while it was being edited, with the new text.
    ///
    /// It keeps its rows, quoted code and block, and gets a new id: the note sent was another one.
    ///
    /// - Parameters:
    ///   - note: The note as it was when the edit began, on the row it shows under now.
    ///   - text: The edited text.
    /// - Returns: The note, `nil` when the text is empty or nothing is reviewed.
    @discardableResult
    package func restoreNote(_ note: LineNote, text: String) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, !trimmed.isEmpty else { return nil }
        var restored = note
        restored.note.id = UUID()
        restored.note.text = trimmed
        changeNotes { $0.append(restored) }
        return restored
    }

    /// Changes the text of a note; empty text removes it.
    package func updateNote(_ id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeNote(id)
            return
        }
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        changeNotes { $0[index].note.text = trimmed }
    }

    /// Removes a note.
    package func removeNote(_ id: UUID) {
        changeNotes { $0.removeAll { $0.id == id } }
    }

    /// Removes every note shown: the target's, or those on the commit it shows.
    package func clearNotes() {
        changeNotes { $0 = [] }
    }

    /// Changes the notes shown: the target's own, kept between launches, or those on the commit it shows.
    private func changeNotes(_ change: (inout [LineNote]) -> Void) {
        guard let target else { return }
        if let commit = comparison.commit {
            let key = Self.commitKey(target, commit.hash)
            var notes = commitNotes[key] ?? []
            change(&notes)
            commitNotes[key] = notes.isEmpty ? nil : notes
            return
        }
        let key = Self.key(target)
        var notes = notesByCopy[key] ?? []
        change(&notes)
        notesByCopy[key] = notes.isEmpty ? nil : notes
        notesChanged()
    }

    /// Types all notes shown as one message into the prompt of `agent`, or of ``targetAgent`` for `nil`, and
    /// switches to its pane, which so becomes the agent Send picks next.
    ///
    /// The notes are cleared once sent; while the place's server does not answer they wait in the agent's pane for
    /// it. Without a running agent a notice says why nothing was sent.
    package func sendNotes(to agent: PaneModel? = nil) {
        guard let target else { return }
        // Notes on a commit live only in this window: they go now or stay.
        if comparison.commit != nil {
            guard let markdown = notesMarkdown, deliver(markdown, to: target, agent: agent, activating: true) else {
                return
            }
            clearNotes()
        } else if isPlaceOffline {
            wait(notesOf: target, for: agent)
        } else {
            send(notesOf: target, activating: true, agent: agent)
        }
    }

    /// Types the notes of `copy` as one message into the prompt of its running agent and clears them.
    ///
    /// - Parameters:
    ///   - copy: The copy whose notes go.
    ///   - activating: Switches to the agent's pane, as Send does.
    ///   - agent: The agent they go to; `nil` for the copy's ``runningAgent(of:)``.
    func send(notesOf copy: WorkspaceModel, activating: Bool, agent: PaneModel? = nil) {
        guard let markdown = ReviewMarkdown.render(notes(of: copy)),
            deliver(markdown, to: copy, agent: agent, activating: activating)
        else { return }
        notesByCopy[Self.key(copy)] = nil
        notesChanged()
    }

    /// Types `markdown` into the prompt of a running agent of `copy`; a notice says why when it cannot.
    ///
    /// - Parameters:
    ///   - markdown: The message.
    ///   - copy: The copy the notes were written on.
    ///   - agent: The agent it goes to; `nil` for the copy's ``runningAgent(of:)``.
    ///   - activating: Switches to the agent's pane, as Send does.
    /// - Returns: True when the text went to the agent.
    func deliver(_ markdown: String, to copy: WorkspaceModel, agent: PaneModel?, activating: Bool) -> Bool {
        guard let project else { return false }
        guard let pane = sendingAgent(agent, of: copy), let tab = project.tab(of: pane) else {
            refuseNotRunning(in: copy)
            return false
        }
        if activating {
            // Focus makes it the agent Send picks next.
            project.tabState.paneFocused(pane)
            project.tabState.activate(tab)
        }
        guard center?.delegate?.sendToAgent(markdown, in: pane, of: project) == true else {
            refuseNotReady(in: copy)
            return false
        }
        return true
    }

    /// Says the notes were not sent to `copy`, as its agent's terminal cannot take them yet.
    func refuseNotReady(in copy: WorkspaceModel) {
        notice = .failure(title: "Notes not sent", detail: "The terminal of \(name(of: copy)) is not ready yet.")
    }

    /// The agent the notes of `copy` go to: `agent` while it runs there, or the copy's ``runningAgent(of:)`` for
    /// `nil`; `nil` when that one does not run.
    func sendingAgent(_ agent: PaneModel?, of copy: WorkspaceModel) -> PaneModel? {
        guard let agent else { return runningAgent(of: copy) }
        return runningAgents(of: copy).first { $0 === agent }
    }

    /// Says nothing was sent to `copy`, as no agent runs there to take the notes.
    func refuseNotRunning(in copy: WorkspaceModel) {
        let agent = AgentKind.defaultAgent.name
        notice = .failure(
            title: "\(agent) is not running",
            detail: "Nothing was sent; the notes stay. Start \(agent) in \(name(of: copy)), then send again."
        )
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
        return agents.filter { $0.command != nil && $0.exit == nil && $0.agentMissing == nil }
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
        stopMergeOfDialog()
        dialog = nil
        dialogGeneration += 1
    }

    func show(_ dialog: ReviewDialog) {
        stopMergeOfDialog()
        self.dialog = dialog
        dialogGeneration += 1
    }

    /// Stops the merge the dialog shown now asked this Mac's host for, which goes on only up to right before git: the
    /// dialog no longer waits for it.
    private func stopMergeOfDialog() {
        guard let merging = mergingInHost, merging.dialog == dialogGeneration, let app else { return }
        mergingInHost = nil
        let deletes = app.hostDeletes(of: project)
        Task { await deletes.stopMerge(merging.id) }
    }
}
