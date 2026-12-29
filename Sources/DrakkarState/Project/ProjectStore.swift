import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// One open project: its model and its parts, made and linked together.
///
/// The parts hold the project's state and logic, and views call them (``tabState``, ``setups``…); the store
/// answers what a part asks of the project as a whole, and of the app.
@MainActor
@Observable
package final class ProjectStore: Identifiable {
    package var id: URL { project.root }
    /// The project's copies, tabs and services, which its parts share.
    package let model: ProjectModel
    /// See ``ProjectModel/project``.
    package var project: Project { model.project }
    /// Where this store's checkout is: the project's root on this Mac, or its place on a server.
    package var place: ProjectPlace {
        ProjectPlace(hostId: services.server?.id ?? services.thisMacId, path: project.root)
    }
    /// See ``ProjectModel/repository``.
    package internal(set) var repository: RepositoryState {
        get { model.repository }
        set { model.repository = newValue }
    }
    /// Hidden stores of the repositories on the first level of a folder of several, in the order of
    /// ``RepositoryState/projects``; the root's own repository is this store.
    package internal(set) var members: [ProjectStore] = []
    // swiftlint:disable:previous whole_store_carried - the stores' own tree
    /// The folder of several this store is a hidden member of; `nil` for a project with a window.
    @ObservationIgnored package private(set) weak var owner: ProjectStore?
    // swiftlint:disable:previous whole_store_reference - the stores' own tree
    /// See ``ProjectModel/main``.
    package var main: WorkspaceModel { model.main }
    /// See ``ProjectModel/workspaces``.
    package internal(set) var workspaces: [WorkspaceModel] {
        get { model.workspaces }
        set { model.workspaces = newValue }
    }
    /// See ``ProjectModel/childWorkspaces``.
    package internal(set) var childWorkspaces: [URL: [WorkspaceModel]] {
        get { model.childWorkspaces }
        set { model.childWorkspaces = newValue }
    }
    /// See ``ProjectModel/agentWorktrees``.
    package internal(set) var agentWorktrees: [URL: [WorkspaceModel]] {
        get { model.agentWorktrees }
        set { model.agentWorktrees = newValue }
    }
    /// See ``ProjectModel/externalWorktrees``.
    package internal(set) var externalWorktrees: [WorkspaceModel] {
        get { model.externalWorktrees }
        set { model.externalWorktrees = newValue }
    }
    /// See ``ProjectModel/tabs``.
    package internal(set) var tabs: [TabModel] {
        get { model.tabs }
        set { model.tabs = newValue }
    }
    /// See ``ProjectModel/activeTabID``.
    package internal(set) var activeTabID: UUID? {
        get { model.activeTabID }
        set { model.activeTabID = newValue }
    }
    /// What agents did while the user did not look: the rows and the project tab ring their dots.
    var unseen = UnseenEvents()
    package internal(set) var dialog: ProjectDialog?
    /// The latest outcome that has no place of its own, read as the result of the operation that set it;
    /// the notice center shows each new one (``ProjectStore/holdingNotices(_:)``).
    package internal(set) var notice: ProjectNotice? {
        didSet { noticeRelay.changed(to: notice, from: oldValue) }
    }
    /// The latest carry of a copy's agent files that wrote something or left a conflict; the notice center
    /// shows each new one of a workspace.
    package internal(set) var agentFilesCarry: AgentFilesCarryNotice? {
        didSet { carryRelay.changed(to: agentFilesCarry, from: oldValue) }
    }
    @ObservationIgnored lazy var noticeRelay = NoticeRelay<ProjectNotice> { [weak self] notice in
        self?.post(.project(notice), category: notice.category)
    }
    @ObservationIgnored lazy var carryRelay = NoticeRelay<AgentFilesCarryNotice> { [weak self] carry in
        // An agent's copy carries its files with its merge, unannounced.
        guard carry.isWorkspace else { return }
        self?.post(.agentFilesCarry(carry), category: .gitReview)
    }
    /// True once the user let the project's language servers run; mirrors its saved preferences.
    package internal(set) var languageServersAllowed = false
    /// The setups and full setups of the project's workspaces and their questions and strips.
    @ObservationIgnored package let setups: WorkspaceSetups
    /// The checks, watches and caches that follow the agents' copies.
    @ObservationIgnored package let agentCopies: AgentCopies
    /// The merges and removals of the project's workspaces under way, and the checks of agents' merged children.
    @ObservationIgnored package let removals: WorkspaceRemovals
    /// The files of the project's workspace settings as its machine last told them, and what they make.
    @ObservationIgnored package let settings: WorkspaceSettingsState
    /// The git state of the main checkout, its refs and the branches the user starred.
    @ObservationIgnored package let gitState: ProjectGitState
    /// The streams on the project's folders, the refreshes they schedule and what those last read.
    @ObservationIgnored let watch: ProjectWatch
    /// The creations of the project's workspaces, what is promised to them and the card of one that failed.
    @ObservationIgnored package let creations: WorkspaceCreation
    /// The project's places on servers in its tab, or how this store of a server's place follows its machine.
    @ObservationIgnored package let places: TabPlaces
    /// The workspaces of a folder of several repositories: their records, the Adds of projects and the members' events.
    @ObservationIgnored package let groups: WorkspaceGroups
    /// The project's tabs: their opening, closing, order and titles, and what is kept about them besides.
    @ObservationIgnored package let tabState: ProjectTabs
    /// The programs of the project's panes: their starts, exits and sessions on a server.
    @ObservationIgnored package let panePrograms: PanePrograms
    /// The lists of the project's copies, their tree, counts and busy state, and the Forget of a missing one.
    @ObservationIgnored package let worktrees: ProjectWorktrees
    /// How the window shows the project: its mode and panels, the name being renamed, the saved positions.
    @ObservationIgnored package let viewState: ProjectViewState

    /// The app the project is open in, as the store itself calls it.
    @ObservationIgnored weak let app: (any ProjectStoreApp)?
    /// The app as the project's window and views read it.
    @ObservationIgnored package weak let windowApp: (any ProjectWindowApp)?
    /// See ``ProjectModel/services``.
    var services: StoreServices { model.services }
    /// What the agents' adapters tell about their files, copies and locks.
    package var agents: AgentRegistry { services.agents }
    /// See ``ProjectModel/isClosed``.
    var isClosed: Bool { model.isClosed }
    /// The project's Review, once it was made; it keeps notes and choices by the path of each copy.
    @ObservationIgnored weak var review: ReviewStore?
    /// The project's files: the tree, the file tabs and the language servers, once they were made.
    @ObservationIgnored package internal(set) weak var files: FilesStore?
    /// The conversations about the place's code, once they were made (``ask``).
    @ObservationIgnored var askStore: AskStore?

    static let log = DrakkarLog(.workspaces)

    init(
        project: Project,
        services: StoreServices,
        app: (any ProjectApp)?,
        owner: ProjectStore? = nil,
        home: ProjectStore? = nil
    ) {
        model = ProjectModel(project: project, services: services)
        self.app = app
        windowApp = app
        self.owner = owner
        watch = ProjectWatch(root: project.root)
        groups = WorkspaceGroups(model: model, watch: watch, owner: owner?.groups, app: app)
        removals = WorkspaceRemovals(model: model, watch: watch, groups: groups, owner: owner?.removals, app: app)
        settings = WorkspaceSettingsState(model: model, app: app)
        setups = WorkspaceSetups(model: model, settings: settings, multiRepo: groups, app: app)
        agentCopies = AgentCopies(model: model, watch: watch, removals: removals, groups: groups, app: app)
        creations = WorkspaceCreation(
            model: model,
            watch: watch,
            settings: settings,
            setups: setups,
            groups: groups,
            app: app
        )
        places = TabPlaces(model: model, home: home, watch: watch, app: app)
        viewState = ProjectViewState(home: home?.viewState, app: app)
        panePrograms = PanePrograms(model: model, app: app)
        tabState = ProjectTabs(
            model: model,
            programs: panePrograms,
            viewState: viewState,
            agentCopies: agentCopies,
            setups: setups,
            creations: creations,
            app: app
        )
        worktrees = ProjectWorktrees(
            model: model,
            watch: watch,
            groups: groups,
            removals: removals,
            agentCopies: agentCopies,
            setups: setups,
            creations: creations,
            tabState: tabState,
            viewState: viewState,
            app: app
        )
        let preferences = app?.preferencesApp.preferences(for: project.root)
        languageServersAllowed = preferences?.languageServersAllowed ?? false
        gitState = ProjectGitState(
            model: model,
            watch: watch,
            groups: groups,
            removals: removals,
            agentCopies: agentCopies,
            worktrees: worktrees,
            branchFavourites: BranchFavourites(
                starred: Set(preferences?.favouriteBranches ?? []),
                unstarred: Set(preferences?.unstarredBranches ?? [])
            )
        )
        model.delegate = self
        groups.delegate = self
        setups.delegate = self
        setups.agentTabs = tabState
        agentCopies.delegate = self
        removals.delegate = self
        settings.delegate = self
        creations.delegate = self
        gitState.delegate = self
        watch.delegate = self
        viewState.delegate = self
        tabState.delegate = self
        panePrograms.delegate = self
        worktrees.delegate = self
        places.delegate = self
    }

    /// Takes what was saved about the project again, as its start does: a server's place once its server's word is
    /// read, any store after another client or machine changed it.
    func takeSavedPreferences() {
        guard let preferences = app?.preferencesApp.preferences(for: project.root) else { return }
        languageServersAllowed = preferences.languageServersAllowed
        let favourites = BranchFavourites(
            starred: Set(preferences.favouriteBranches),
            unstarred: Set(preferences.unstarredBranches)
        )
        if gitState.branchFavourites != favourites { gitState.branchFavourites = favourites }
        for workspace in model.workspaces where !workspace.isMain {
            let name = preferences.workspaceNames[PathKey.normalized(workspace.path)]
            if workspace.displayName != name { workspace.rename(name) }
        }
    }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferencesApp.preferences(for: project.root)
        change(&entry)
        app.preferencesApp.remember(entry)
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        stopWatching()
    }

    // MARK: - Derived

    /// See ``ProjectModel/orderedTabs``.
    package var orderedTabs: [TabModel] { model.orderedTabs }

    /// See ``ProjectModel/openTabs``.
    package var openTabs: [TabModel] { model.openTabs }

    /// See ``ProjectModel/activeTab``.
    package var activeTab: TabModel? { model.activeTab }

    /// See ``ProjectModel/mainTabs``.
    package var mainTabs: [TabModel] { model.mainTabs }

    /// See ``ProjectModel/topLevelWorkspaces``.
    package var topLevelWorkspaces: [WorkspaceModel] { model.topLevelWorkspaces }

    /// See ``ProjectModel/workspaceTree``.
    package var workspaceTree: [(workspace: WorkspaceModel, depth: Int)] { model.workspaceTree }

    /// See ``ProjectModel/children(of:)``.
    package func children(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        model.children(of: workspace)
    }

    /// See ``ProjectModel/parentWorkspace(of:)``.
    package func parentWorkspace(of copy: WorkspaceModel) -> WorkspaceModel? {
        model.parentWorkspace(of: copy)
    }

    /// See ``ProjectModel/tab(id:)``.
    package func tab(id: UUID) -> TabModel? {
        model.tab(id: id)
    }

    /// See ``ProjectModel/tab(of:)``.
    package func tab(of pane: PaneModel) -> TabModel? {
        model.tab(of: pane)
    }

    /// See ``ProjectModel/tabs(for:)``.
    package func tabs(for workspace: WorkspaceModel) -> [TabModel] {
        model.tabs(for: workspace)
    }

    /// True when the sidebar lists the tabs of the copy at `path` in rows of their own: it has more
    /// than one and its folder is there.
    package func listsTabRows(at path: URL) -> Bool {
        guard let workspace = workspace(at: path), workspace.availability == .present else { return false }
        return tabs(for: workspace).count > 1
    }

    /// The working copy a tab runs in.
    package func workspace(of tab: TabModel) -> WorkspaceModel {
        workspace(at: tab.workspacePath) ?? main
    }

    /// The working copy at `path`: the main checkout, a workspace, an agent's copy or an external worktree;
    /// in a folder of several repositories, the workspace one of whose projects' worktrees is there too.
    package func workspace(at path: URL) -> WorkspaceModel? {
        if path == main.path { return main }
        return copies.first { $0.path == path } ?? groups.groupWorkspace(withMemberAt: path)
    }

    /// The workspace at `path` as its machine spells it, which may be other than the lists do (`/private/var/…`).
    func workspace(spelledAnyWay path: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(path)
        return workspace(at: path) ?? copies.first { PathKey.normalized($0.path) == key }
    }

    /// See ``ProjectModel/copies``.
    var copies: [WorkspaceModel] { model.copies }

    /// The folder new workspaces go to inside the project, which may not be made yet.
    package var workspacesFolder: URL {
        project.root.appending(
            path: app?.settings.inRepositoryWorktreesFolder ?? Settings.inRepositoryDefaultWorktreesFolder,
            directoryHint: .isDirectory
        )
    }

    /// See ``ProjectModel/agentWorktrees(of:)``.
    package func agentWorktrees(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        model.agentWorktrees(of: workspace)
    }

    /// See ``ProjectModel/status``.
    package var status: AgentStatus { model.status }

    /// See ``ProjectModel/mainStatus``.
    package var mainStatus: AgentStatus { model.mainStatus }

    /// The name of the main checkout's tabs and row: its branch, or the folder without git.
    ///
    /// A rebase detaches HEAD while it runs, so then it is the branch being rebased; `HEAD` only for a
    /// detached HEAD of the user's own, such as a checked-out tag. Git commands take the real
    /// ``WorkspaceModel/branch`` of ``main``, never this name.
    package var mainName: String {
        guard repository.isGit else { return project.name }
        return main.branch ?? gitState.inProgress?.branch ?? "HEAD"
    }

    /// The branch the title bar shows: the main checkout's; in a folder of several repositories, the
    /// branch most of them are on and how many others, such as `main +2`.
    package var branchSummary: String {
        guard case .multiRepo = repository else { return mainName }
        let stores = (repository.isGit ? [self] : []) + members
        return Self.branchSummary(stores.map(\.mainName)) ?? mainName
    }

    /// The second line of a workspace row: `needs you`, `stopped`, `shell`; the agent's word without its
    /// name, which the row's tab already shows.
    package func note(for workspace: WorkspaceModel) -> String {
        noteNamingAgent(for: workspace).text
    }

    /// The second line of the workspace's row in the sidebar: a stopped merge or rebase before the agent's word, and
    /// why a merged workspace whose agents rest stays: `merged · 2 files not carried`.
    ///
    /// The Changes panel, its targets and agents keep ``note(for:)``, the agent's word.
    package func rowNote(for workspace: WorkspaceModel) -> String {
        rowLine(for: workspace).text
    }

    /// The tooltip of the workspace's row in the sidebar: `2 synced files not carried to ws-1`.
    ///
    /// It comes with ``rowNote(for:)``'s `merged · 2 files not carried`; `nil` otherwise.
    package func rowTip(for workspace: WorkspaceModel) -> String? {
        rowLine(for: workspace).tip
    }

    /// ``rowNote(for:)`` as its row reads once a setup ended there, without the command of one that runs: for clients
    /// that are told no commands.
    func noteWithoutCommands(for workspace: WorkspaceModel) -> String {
        setups.status(at: workspace.path)?.rowNote ?? rowLine(for: workspace, namesCommand: false).text
    }

    private func rowLine(for workspace: WorkspaceModel, namesCommand: Bool = true) -> WorkspaceNote {
        guard setupNote(for: workspace) == nil, let stopped = workspace.stoppedOperation else {
            return noteNamingAgent(for: workspace, inRow: true, namesCommand: namesCommand)
        }
        return WorkspaceNote(agent: nil, text: Self.operationNote(stopped))
    }

    /// The second line of a workspace row with the agent its words are about, for a line that names it:
    /// `Claude in backend · working`.
    package func noteNamingAgent(for workspace: WorkspaceModel) -> WorkspaceNote {
        noteNamingAgent(for: workspace, inRow: false)
    }

    private func noteNamingAgent(for workspace: WorkspaceModel, inRow: Bool, namesCommand: Bool = true)
        -> WorkspaceNote
    {
        let plain = { (text: String) in WorkspaceNote(agent: nil, text: text) }
        if let note = setupNote(for: workspace, namesCommand: namesCommand) { return plain(note) }
        let own = tabs(for: workspace)
        if own.count > 1 { return note(forTabs: own, of: workspace, inRow: inRow) }
        let noTab = plain(workspace.isMerged ? "No tab open · merged" : "No tab open · click to open")
        guard let tab = own.first else {
            guard let stopped = workspace.stoppedAgent else { return noTab }
            return stopped == .shell ? plain("shell · stopped") : WorkspaceNote(agent: stopped, text: "stopped")
        }
        guard tab.isOpen else { return noTab }
        guard let pane = tab.statusPane ?? tab.orderedPanes.first else { return plain("") }
        if pane.kind == .shell { return plain(workspace.isMerged ? "shell · merged" : "shell") }
        guard workspace.isMerged else { return WorkspaceNote(agent: pane.kind, text: pane.statusWord) }
        // A finished agent's word gives way to "merged"; a busy one keeps it.
        guard !pane.displayStatus.isBusy else {
            return WorkspaceNote(agent: pane.kind, text: "\(pane.statusWord) · merged")
        }
        let kept = inRow ? keptForFiles(workspace) : nil
        return WorkspaceNote(agent: pane.kind, text: kept?.text ?? "merged", tip: kept?.tip)
    }

    /// `merged · 2 files not carried` and its tooltip `2 synced files not carried to ws-1`: the synced-file edits the
    /// host found kept a merged workspace; `nil` when none did or they could not be counted.
    private func keptForFiles(_ workspace: WorkspaceModel) -> WorkspaceNote? {
        guard workspace.isMerged, let lost = workspace.notCarried, let short = lost.shortSummary else { return nil }
        return WorkspaceNote(agent: nil, text: "merged · " + short, tip: lost.summary)
    }

    /// The second line of a workspace row while a merge or rebase stopped halfway in it waits for the user:
    /// `merging · 2 conflicts`, `rebasing · 1 conflict`, or the verb alone once no file holds a conflict.
    ///
    /// The row shows it in yellow, with a yellow dot, while ``WorkspaceModel/stoppedOperation`` is set.
    static func operationNote(_ operation: GitOperation) -> String {
        let verb = String(OperationText.branchState(operation).dropFirst(2).prefix { $0 != " " })
        let conflicts = operation.conflictedPaths.count
        guard conflicts > 0 else { return verb }
        return "\(verb) · " + plural(conflicts, "conflict")
    }

    /// The second line of a workspace row while it is made, set up or brought to the full setup: `creating…`,
    /// `setting up · uv sync`, `full setup…`; `nil` otherwise.
    private func setupNote(for workspace: WorkspaceModel, namesCommand: Bool = true) -> String? {
        let settingUp = { (command: String) in
            command.isEmpty || !namesCommand ? "setting up" : "setting up · \(command)"
        }
        if let creating = creations.pending.first(where: { $0.name == workspace.folderName }) { return creating.note }
        if let command = setups.running[PathKey.normalized(workspace.path)] {
            return settingUp(command)
        }
        // A setup its server runs itself, for an agent there: the same words as the window's own.
        if let server = setups.serverSetup(at: workspace.path) {
            if server.isFull { return "full setup…" }
            return settingUp(server.command)
        }
        if let group = setups.groupSetupNote(at: workspace.path) { return group }
        // The agent runs on during a full setup: its "needs you" comes first.
        if let full = setups.fullSetupNote(at: workspace.path), status(of: workspace) != .needsYou { return full }
        // Its agent starts after "Run this setup?"; until then the row reads as still being made.
        if setups.waitsForApproval(workspace.path), tabs(for: workspace).isEmpty { return "creating…" }
        return nil
    }

    /// True while a workspace is still being made ready: its setup runs, or its agent waits for "Run this
    /// setup?"; its row has a grey ring and no counts.
    package func isPreparing(_ workspace: WorkspaceModel) -> Bool {
        let key = PathKey.normalized(workspace.path)
        guard setups.running[key] == nil else { return true }
        if let server = setups.serverSetup(at: workspace.path), !server.isFull { return true }
        let setsUp = setups.waitsForApproval(workspace.path) || setups.groups[key]?.phase == .running
        return setsUp && tabs(for: workspace).isEmpty
    }

    /// The second line of a workspace row with several tabs: `needs you · 2 tabs`; in the sidebar, a merged one kept
    /// for its synced files says why in place of the count, which its tab rows show: `merged · 2 files not carried`.
    private func note(forTabs own: [TabModel], of workspace: WorkspaceModel, inRow: Bool) -> WorkspaceNote {
        let agents = own.compactMap(\.statusPane)
        let status = AgentStatus.rollup(agents.map(\.displayStatus))
        var parts: [String] = []
        // A finished agent's word gives way to "merged", as on a row of one tab.
        if !agents.isEmpty, !workspace.isMerged || status.isBusy {
            let starting = status == .working && agents.contains { $0.isStarting && $0.launch.unready == nil }
            // The red word is the one of the agent that set it, such as "not started" for a refused terminal.
            let failed = status.isFailure ? agents.first { $0.displayStatus.isFailure } : nil
            parts.append(starting ? "starting" : failed?.statusWord ?? status.word)
        }
        if workspace.isMerged, !status.isBusy, inRow, let kept = keptForFiles(workspace) { return kept }
        if workspace.isMerged { parts.append("merged") }
        parts.append("\(own.count) tabs")
        return WorkspaceNote(agent: nil, text: parts.joined(separator: " · "))
    }

    /// See ``ProjectModel/status(of:)``.
    package func status(of workspace: WorkspaceModel) -> AgentStatus {
        model.status(of: workspace)
    }

    package var mainRowName: String { multiRepoRootRow == nil ? mainName : project.name }

    package var mainRowNote: String { multiRepoRootRow?.note ?? mainNote }

    /// The second line of the main row: `uncommitted · 2 tabs`; untracked files alone do not count.
    ///
    /// A single tab is folded into the row, which then says the state alone: `uncommitted`, or nothing.
    package var mainNote: String {
        let count = mainTabs.count
        let state: String? =
            switch repository {
            case .git(hasCommits: false): "no commits yet"
            case .git where gitState.trackedChangeCount > 0, .multiRepo where gitState.trackedChangeCount > 0:
                "uncommitted"
            default: nil
            }
        if count == 1 { return state ?? "" }
        let tabsText = count == 0 ? "no tabs open" : "\(count) tabs"
        return [state, tabsText].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: - Layout

    /// The tabs and panes to restore on the next launch.
    func layout() -> ProjectLayout {
        if let saved = tabState.layoutToRestore { return saved }
        let diffs = tabState.diffLayouts
        let awaited = creations.awaitedAgents
        return ProjectLayout(
            root: project.root,
            workspaces: tabState.workspaceLayouts(),
            selectedWorkspace: activeTab.map(\.workspacePath),
            mode: viewState.mode.rawValue,
            rightPanels: viewState.savedRightPanels,
            review: viewState.reviewPosition,
            backlogCardWidth: viewState.backlogCardWidth,
            places: places.savedLayouts(),
            shownPlace: places.savedShown?.rawValue,
            diffs: diffs.tabs.isEmpty ? nil : diffs.tabs,
            selectedDiff: diffs.selected,
            awaitedAgents: awaited.isEmpty ? nil : awaited
        )
    }

    /// Opens the saved tabs again, agents resuming their sessions, and the saved mode and panels; a project
    /// left without tabs shows the empty state, where the user picks a shell or an agent himself.
    ///
    /// - Parameters:
    ///   - layout: The saved tabs and mode.
    ///   - startingPanes: Whether the panes start now; a place whose server does not answer shows its tabs, and its
    ///     panes start once the server answers (``ProjectTabs/startWaitingPanes()``).
    func restore(_ layout: ProjectLayout, startingPanes: Bool = true) {
        tabState.layoutToRestore = nil
        places.restore(layout)
        tabState.restoreTabs(layout, startingPanes: startingPanes)
        creations.restore(layout.awaitedAgents ?? [])
        viewState.reviewPosition = layout.review
        let isServerPlaceOfATab = places.home != nil
        if !isServerPlaceOfATab { viewState.restoreRightPanels(layout.rightPanels) }
        viewState.backlogCardWidth = layout.backlogCardWidth
        // After the tabs: activating one switches to Workspaces.
        viewState.show(layout.mode.flatMap(WorkMode.init(rawValue:)) ?? .workspaces)
        // In that mode: the place takes the mode of the one on show.
        app?.machinesApp.showWaitingPlace(of: self)
    }

    // MARK: - Lifecycle

    /// Reads the repository state and starts watching the folder.
    func load() async {
        await settings.reload()
        await refreshRepository()
        await watch.start()
        // What changed on any machine while Drakkar was away goes now.
        app?.machinesApp.sharedFiles.filesChanged(in: self)
        await tellMergeStashes()
        // Subagents of an earlier run are gone: their clean copies have nothing left to give.
        let copies = agentCopies.subagentCopies().map(\.copy)
        if let app {
            let launch = app.subagentsApp.subagentActivity.launchedAt
            let earlier = copies.filter { copy in
                // Without a date it may be this run's: kept rather than taken for over.
                watch.madeAt(of: copy.path).map { $0 < launch } ?? false
            }
            app.subagentsApp.subagentActivity.noteEarlierCopies(earlier.map(\.path))
        }
        agentCopies.scheduleSubagentCopyChecks(of: copies)
    }

    /// Tells main's uncommitted changes a merge set aside in the stash and did not put back: Drakkar quit
    /// or failed between the two, and nothing else would ever name them.
    ///
    /// A member, which has no window, tells it in its folder's window and names its repository.
    private func tellMergeStashes() async {
        let place = owner == nil ? nil : project.root.lastPathComponent
        guard let stashes = try? await services.git.mergeStashes(in: project.root), let newest = stashes.first else {
            return
        }
        // Re-check after await: the folder of a member may have closed meanwhile.
        guard let shown = owner == nil ? self : owner, shown.notice == nil else { return }
        let commit = String(newest.commit.prefix(7))
        shown.notice = .failure(
            title: "Uncommitted changes\(place.map { " of \($0)" } ?? "") kept in stash \(commit)",
            detail: "A merge of \(newest.merged) set them aside and did not put them back. "
                + "Bring them back with git stash pop --index stash@{\(newest.index)}\(place.map { " in \($0)" } ?? "")."
        )
    }

    func stopWatching() {
        watch.stop()
        // A closed project removes nothing by itself: no window would show the notice or its Undo.
        removals.stop()
        agentCopies.stop()
        places.stop()
    }

    /// Stops every pane: the project is closing.
    func close() {
        model.isClosed = true
        // The machine stops following the list of a project no window shows.
        let (inventory, root) = (services.inventory, project.root)
        Task { await inventory.unfollow(root) }
        for member in members { member.close() }
        members = []
        askStore?.close()
        // Notes written while a place's server did not answer would go with its store: the tab's own too, for a
        // project that lives only on a server.
        app?.machinesApp.keepHeldNotes(of: (isServerPlace && places.home == nil ? [self] : []) + places.stores)
        places.closeStores()
        app?.agentRunsApp.agentsStopped(tabs.flatMap(\.orderedPanes))
        stopWatching()
        // Closed while it loaded: the layout went back to Welcome and must not open here.
        tabState.dropSavedTabs()
        // Their notifications and notices would open nothing: the tabs come back with new ids.
        for tab in tabs { app?.noticesApp.forgetNotifications(of: tab) }
        tabs.removeAll()
        app?.noticesApp.inbox.noteAgentStatusChanged()
    }

    /// Goes on over `services`, made over the client that took the place of the one this store's server was reached
    /// through, as after the server was removed and added again: its tabs and panes stay, their sessions show through
    /// the new client, and its Files call the server through it.
    func take(_ services: StoreServices) {
        guard let old = self.services.server?.client, let client = services.server?.client else { return }
        let stores = [self] + members
        for store in stores { store.model.take(services) }
        for pane in stores.flatMap(\.tabs).flatMap(\.orderedPanes) {
            pane.moveSession(from: old, to: client, terminals: services.serverTerminals)
        }
        for store in stores { store.files?.takeServices(of: store) }
    }
}

/// The second line of a workspace row and the agent its words are about.
package struct WorkspaceNote: Equatable, Sendable {
    /// The agent whose status the words are, which the row itself leaves unnamed; `nil` for a shell's
    /// line, which names it, and for several tabs, none or a workspace being made.
    package var agent: AgentKind?
    /// `working`, `merged`, `shell`, `needs you · 2 tabs`.
    package var text: String
    /// The row's tooltip, such as `2 synced files not carried to ws-1`; `nil` for none.
    package var tip: String?

    package init(agent: AgentKind?, text: String, tip: String? = nil) {
        self.agent = agent
        self.text = text
        self.tip = tip
    }
}
