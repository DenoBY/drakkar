import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// One open project: its working copies, tabs, panes and git state.
///
/// Views read it and call its methods; it calls git and worktree services and asks the
/// ``AppStore`` to start agents.
@MainActor
@Observable
package final class ProjectStore: Identifiable {
    package var id: URL { project.root }
    package let project: Project
    /// Where this store's checkout is: the project's root on this Mac, or its place on a server.
    package var place: ProjectPlace {
        ProjectPlace(hostId: services.server?.id ?? services.thisMacId, path: project.root)
    }
    package internal(set) var repository: RepositoryState = .unknown
    /// Hidden stores of the repositories on the first level of a folder of several, in the order of
    /// ``RepositoryState/projects``; the root's own repository is this store.
    package internal(set) var members: [ProjectStore] = []
    /// The folder of several this store is a hidden member of; `nil` for a project with a window.
    @ObservationIgnored package private(set) weak var owner: ProjectStore?
    /// Stores of the project's places on servers whose host answered this run, in the order of its places; only
    /// the store of a project's tab has them (``AppStore/syncPlaces(of:)``).
    package internal(set) var placeStores: [ProjectStore] = []
    /// The store of the project's tab, which shows this store of a server's place; `nil` for that store itself.
    @ObservationIgnored package internal(set) weak var home: ProjectStore?
    /// The store of a server's place the project's tab shows: the one of the row or tab last picked;
    /// `nil` while the tab shows its own.
    package internal(set) var shownPlace: ProjectStore?
    /// True while this store of a server's place follows its machine: its host answers and it read the place since.
    @ObservationIgnored var isPlaceLive = false
    /// Review notes the last run held for this place's server, until its Review takes them; observed, as the panes
    /// show the notes waiting in them from here until then.
    package var cachedHeldNotes: HeldReviewNotes?
    /// The sessions of this place on its server as the Sessions list last read them, or as the last run kept them:
    /// what the list shows while the server does not answer; `nil` before either.
    package internal(set) var listedSessions: [SessionSummary]?
    /// True once the Sessions list read this place's sessions from its server, since the server last stopped answering:
    /// until then, while it answers, the list says they load.
    package internal(set) var sessionsListed = false
    /// Follows the server's word on the place's list of workspaces, such as one its agent made.
    @ObservationIgnored var placeListWatch: [Task<Void, Never>] = []
    /// The project's own checkout: YOUR BRANCH, or YOUR FOLDER without git.
    package let main: WorkspaceModel
    /// Workspaces of the project, in the workspace root and the old in-repository folder, in creation
    /// order; a missing one stays while it has tabs.
    package internal(set) var workspaces: [WorkspaceModel] = []
    /// Child workspaces by the path of their parent, one of ``workspaces``; ``workspaces`` holds them too.
    ///
    /// A child whose parent is not listed is not here: it is a top-level workspace.
    package internal(set) var childWorkspaces: [URL: [WorkspaceModel]] = [:]
    /// Agents' copies by the path of the copy they are shown under: ``main`` or one of ``workspaces``.
    package internal(set) var agentWorktrees: [URL: [WorkspaceModel]] = [:]
    /// Worktrees of the repository that are neither the project's nor its agents', for the EXTERNAL group.
    package internal(set) var externalWorktrees: [WorkspaceModel] = []
    /// Every tab, open or running in the background, in creation order as the user reordered it
    /// (``moveTab(_:to:)``).
    package internal(set) var tabs: [TabModel] = []
    package internal(set) var activeTabID: UUID? {
        // The Files tree follows the copy of the tab in front, and a file tab shows its file.
        didSet { if activeTabID != oldValue { files?.followActiveTab() } }
    }
    /// What agents did while the user did not look: the rows and the project tab ring their dots.
    var unseen = UnseenEvents()
    /// Commits the main branch is ahead of and behind its upstream.
    package internal(set) var ahead = 0
    package internal(set) var behind = 0
    /// Goes up each time refs may have moved: a ref file changed, or the full pass ran.
    ///
    /// The Git log reads its labels again on it, as a push of a branch not checked out changes none of the counts.
    package internal(set) var refsRevision = 0
    /// The branches ``branchRefs()`` read last and the ``refsRevision`` that read began at.
    @ObservationIgnored var lastRefsRead: (revision: Int, refs: [BranchRef])?
    /// The main branch's upstream, which ``ahead`` and ``behind`` compare with; `nil` until the
    /// status is first read, so the tooltip does not call a tracking branch unpushed meanwhile.
    package internal(set) var upstream: UpstreamState?
    /// Branches the user starred, and default ones they unstarred; ``isFavourite(_:)`` reads them.
    package internal(set) var branchFavourites = BranchFavourites()
    /// The branch `origin/HEAD` names, else `main` or `master`, read with the refs; `nil` before that or
    /// when there is none.
    package internal(set) var defaultBranch: String?
    /// Files with uncommitted changes in the main checkout.
    package internal(set) var uncommittedCount = 0
    /// The part of ``uncommittedCount`` that touches tracked files; untracked files alone leave it zero.
    package internal(set) var trackedChangeCount = 0
    /// The merge or rebase stopped halfway in the main checkout.
    package internal(set) var inProgress: GitOperation?
    /// Setup script of the last workspace made with options, offered again next time.
    package internal(set) var setupCommand: String?
    package var mode: WorkMode = .workspaces
    /// The session ``showSession(_:)`` asked for; the Sessions mode takes it once its list holds it.
    var sessionToShow: String?
    /// The copy and file the Review mode shows, saved for the next launch; Review keeps it current.
    package internal(set) var reviewPosition: ReviewPosition?
    /// Width the user dragged the Backlog's task card to, saved with the project; `nil` for the default.
    package internal(set) var backlogCardWidth: Double?
    /// The backlog task Show on an agent's notice asked for; the Backlog selects it when it comes on screen.
    package internal(set) var backlogTaskToShow: Int?
    /// The UNVERSIONED group of the Commit window, per copy; the window comes and goes, the fold stays
    /// while Drakkar runs.
    var commitUnversionedFolds = CopyFolds()
    /// The panels of the project's tab when this is its store; a store of a server's place reads its tab's
    /// (``panels``).
    var ownPanels = TabPanels()
    /// True while the Inbox covers the side panel and the work area of this project; no mode, so the mode stays.
    package var isInboxOpen: Bool {
        guard let window = app?.window(of: self) else { return false }
        return window.isInboxOpen && window.selectedProject?.shownStore === self
    }
    /// Counts changes of the files that hold workspace settings; open Workspace settings reload on it.
    package internal(set) var workspaceConfigRevision = 0
    /// The files of the project's workspace settings as its machine last told them (``reloadWorkspaceSettings()``):
    /// what ``workspaceSettings()`` reads.
    package internal(set) var workspaceSettingsFiles = WorkspaceSettingsFiles()
    /// How many reads of ``workspaceSettingsFiles`` began, and the latest one taken: an older read that ends
    /// last does not replace a newer one.
    @ObservationIgnored var workspaceSettingsReads = (began: 0, taken: 0)
    /// How many Workspace settings sheets of the project are open.
    ///
    /// The UI counts them as they show and close. An agent's save shows no notice while one is: the
    /// sheet shows the change itself.
    @ObservationIgnored package var workspaceSettingsOpenCount = 0
    package internal(set) var renaming: RenameTarget?
    /// Workspaces being created, in the order they were asked for; each has a "creating…" row.
    package internal(set) var creatingWorkspaces: [PendingWorkspace] = []
    /// "Run this setup?" questions in the order they came, one per distinct set of commands; each
    /// answer covers every workspace waiting on it.
    package internal(set) var setupApprovals: [SetupApproval] = []
    /// The question the dialog shows: the first in line.
    package var setupApproval: SetupApproval? { setupApprovals.first }
    /// What happened to the setup of each workspace whose strip is showing, by normalized path.
    package internal(set) var setupStatuses: [String: WorkspaceSetupStatus] = [:]
    /// The first command of each setup running after "Run this setup?", by normalized path.
    package internal(set) var runningSetups: [String: String] = [:]
    /// The first command of each full setup running, by normalized path; apart from ``runningSetups``,
    /// as a full setup neither keeps the workspace preparing nor holds the agent that made it.
    package internal(set) var runningFullSetups: [String: String] = [:]
    /// How the setup of the projects of each workspace of several repositories of this folder goes, by the
    /// normalized path of the workspace's folder: running, waiting for "Run this setup?" or failed.
    package internal(set) var groupSetups: [String: GroupSetupState] = [:]
    /// "Run this setup?" of new workspaces of several repositories of this folder, one per workspace, in the
    /// order they came.
    package internal(set) var groupSetupApprovals: [GroupSetupApproval] = []
    /// Each running setup or full setup of a listed workspace, by normalized path; Stop setup and
    /// Delete cancel it.
    @ObservationIgnored var setupTasks: [String: Task<WorkspaceCommandRun?, Never>] = [:]
    /// The run of the setups of the projects of each workspace of several repositories, by the normalized
    /// path of the workspace's folder; Stop setup cancels it.
    @ObservationIgnored var groupSetupTasks: [String: Task<[GroupSetupRun], Never>] = [:]
    /// The worktree service's part of each creation, by ``PendingWorkspace/id``; Stop setup cancels it
    /// once its setup started.
    @ObservationIgnored var creationTasks: [PendingWorkspace.ID: Task<CreatedWorkspace, any Error>] = [:]
    package internal(set) var workspaceError: WorkspaceCreationError?
    package internal(set) var dialog: ProjectDialog?
    /// True when the main checkout has uncommitted changes.
    package var hasUncommittedChanges: Bool { uncommittedCount > 0 }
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

    /// The app the project belongs to.
    @ObservationIgnored package internal(set) weak var app: AppStore?
    /// The saved layout while the project still loads, kept so a save in the meantime does not lose it.
    @ObservationIgnored var layoutToRestore: ProjectLayout?
    /// True from the project's appearing until ``AppStore`` has loaded it and placed its tabs.
    @ObservationIgnored private(set) var isOpening = false
    @ObservationIgnored private var openingWaiters: [CheckedContinuation<Void, Never>] = []
    /// Saved tabs of copies git did not list when they were restored, such as while git failed or
    /// an external disk was not mounted: they are saved again as they were and open once the copy
    /// shows up.
    @ObservationIgnored var unplacedLayouts: [WorkspaceLayout] = []
    /// The saved tabs of the project's places on servers whose store is not made yet: each comes back once its
    /// server answers.
    @ObservationIgnored var pendingPlaceLayouts: [PlaceLayout] = []
    /// The server whose place the project's tab showed when Drakkar quit: shown again once its store is made, unless
    /// the user picked another place first.
    @ObservationIgnored var placeToShow: HostID?
    /// Asks git again after a repository check failed; the pause doubles up to a few minutes.
    @ObservationIgnored var repositoryRetry: Task<Void, Never>?
    @ObservationIgnored var repositoryRetryDelay: Duration?
    /// Over the client its server is reached through now, for a server's place (``take(_:)``).
    @ObservationIgnored private(set) var services: StoreServices
    /// What the agents' adapters tell about their files, copies and locks.
    package var agents: AgentRegistry { services.agents }
    /// The terminal tab each copy showed last, by the copy's path: a click on its row opens it.
    @ObservationIgnored var lastTabIDs: [URL: UUID] = [:]
    /// Focus changes so far; stamps ``PaneModel/focusOrder``.
    @ObservationIgnored var focusCount = 0
    @ObservationIgnored var watchTask: Task<Void, Never>?
    /// True from ``startWatching()`` to ``stopWatching()``; a member watches without a stream of its own.
    @ObservationIgnored var isWatching = false
    /// Checks which repositories a folder of several holds after its first level changed.
    @ObservationIgnored var projectsCheck: Task<Void, Never>?
    /// Streams on the workspaces folder outside the project and on `<common dir>/worktrees` outside it,
    /// by normalized path.
    @ObservationIgnored var folderWatchTasks: [String: Task<Void, Never>] = [:]
    /// Calls of ``updateFolderWatches()`` so far: only the last one to start changes the watches.
    @ObservationIgnored var folderWatchUpdates = 0
    /// Leaves out the events of agents' copies and other worktrees inside the watched folders.
    @ObservationIgnored var watchFilter = WorktreeEventFilter()
    /// The worktrees as last read, for their gitdirs, locks and nesting.
    @ObservationIgnored var inventory: Inventory?
    /// Where the workspaces live with the current Settings, from the last refresh.
    @ObservationIgnored var worktreeLayout: WorktreeLayout?
    /// The Location's folder inside the repository that `info/exclude` was seen to hold, so it is
    /// written once and tried again after a failure.
    @ObservationIgnored var excludedLocationFolder: String?
    @ObservationIgnored var commonDir: URL?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    /// What the next git refresh reads, gathered from the requests since the last one started.
    @ObservationIgnored var pendingRefresh: GitRefreshScope?
    /// Agents' child workspaces to check for a merge into their parent, by normalized path.
    @ObservationIgnored var pendingMergeChecks: Set<String> = []
    @ObservationIgnored var mergeCheckTask: Task<Void, Never>?
    /// Merged children this Mac's host is removing once the window retired their tabs, by normalized path.
    @ObservationIgnored var removingMerged: [String: RemovingMerged] = [:]
    /// Worktrees a removal plan tears down, removes or drops while it is under way, by normalized path.
    @ObservationIgnored var removingWorktrees: Set<String> = []
    /// True while Clean up moves clean agents' copies to the trash, so two never run at once.
    @ObservationIgnored var isCleaningCopies = false
    /// When a listing first found each subagent's copy in the agents folder that still has no marker, by
    /// normalized path (``markerWaitStart(of:isKnown:firstListing:)``).
    @ObservationIgnored var copiesAwaitingMarker: [String: ContinuousClock.Instant] = [:]
    /// How long a new subagent's copy stays out of the lists waiting for its marker before it shows without
    /// an owner.
    @ObservationIgnored var markerWait = Duration.seconds(10)
    /// The rows of subagents' copies of this folder's workspaces when the folder has no git, which no
    /// worktree list names, by the copy's normalized folder.
    @ObservationIgnored var groupCopyRows: [String: GroupCopyRow] = [:]
    /// Subagents' copies to check for removal, by normalized path; one task checks them in turn.
    @ObservationIgnored var pendingSubagentChecks: Set<String> = []
    @ObservationIgnored var subagentCheckTask: Task<Void, Never>?
    /// Checks the processes that keep copies busy, while any does, for having exited.
    @ObservationIgnored var busyProcessWatch: Task<Void, Never>?
    /// True once the project closed: it checks no more copies.
    @ObservationIgnored private(set) var isClosed = false
    /// Copies whose agent files to check for a merge either way, by normalized path; one task checks them in turn.
    @ObservationIgnored var pendingAgentFileChecks: Set<String> = []
    @ObservationIgnored var agentFileCheckTask: Task<Void, Never>?
    /// Agents' copies the last quit check found Drakkar's own work in, by normalized path
    /// (``checkCopiesStoppedByQuit()``).
    @ObservationIgnored var copiesStoppedByQuit: Set<String> = []
    /// What git's trial merges said about branches whose commits a parent lacks, by both commits:
    /// whether the parent has their changes anyway (``ProjectStore/hold(of:in:)``).
    @ObservationIgnored var heldChanges: [HeldChangesKey: Bool] = [:]
    /// How a parent's commit holds a copy's commit, by both commits (``ProjectStore/hold(of:in:)``).
    @ObservationIgnored var parentHolds: [HeldChangesKey: ParentHold] = [:]
    /// The branches and remote branches as last read for the copies' work, and the number that names
    /// that set of refs: it changes whenever a read finds them different.
    @ObservationIgnored var branchTips: (tips: [String], generation: Int) = ([], 0)
    /// The local branches as last read for where workspaces merge, `nil` before any read
    /// (``readLocalBranches()``): a base checked out nowhere is merged into only once found here.
    package internal(set) var localBranches: Set<String>?
    /// Reads of the refs for the copies' work started so far; each one's number orders the work it reads.
    @ObservationIgnored var refsReads = 0
    /// Unique commits of branches, by branch, as counted with the refs of ``branchTips`` generation.
    @ObservationIgnored var uniqueCommitCounts: (generation: Int, counts: [String: Int]) = (0, [:])
    /// Workspaces being merged or removed right now, by normalized path.
    ///
    /// The user's Merge or Delete from Review claims one, and so does Drakkar's removal of a merged
    /// child once its last check passed. Whoever claims it first has it; the other leaves it alone.
    @ObservationIgnored var finishingByUser: Set<String> = []
    /// `ws-N` names promised to workspaces being created when the store has no app; with one,
    /// ``AppStore/reservedWorkspaceNames`` holds them for every project (``reservedWorkspaceNames``).
    @ObservationIgnored var ownReservedNames: Set<String> = []
    @ObservationIgnored var ownReleasedNames = 0
    /// Branches promised to workspaces being created, before git has made them.
    @ObservationIgnored var reservedBranches: Set<String> = []
    /// Projects being added to a workspace of several repositories, by the workspace's id and the project.
    @ObservationIgnored var addingProjects: Set<String> = []
    /// Reads of members under way (``loadMembers(_:)``): the records of workspaces of several repositories
    /// are made again from every member once they end, not on each member's list.
    @ObservationIgnored var membersLoading = 0
    /// Workspaces of several repositories being made, or rolled back, by id.
    ///
    /// No record is made from their markers, which a project's list may name before the creation is over:
    /// only the creation writes one.
    @ObservationIgnored var unsavedGroups: Set<UUID> = []
    /// How many inventories the records of workspaces of several repositories were made from so far.
    @ObservationIgnored var groupRecoveryReads = 0
    /// Names chosen for agents' child workspaces whose creation has not reserved its branch yet, lowercased.
    @ObservationIgnored var reservedChildNames: Set<String> = []
    /// Workspaces asked for a block of ports this run, by normalized path.
    @ObservationIgnored var portsAsked: Set<String> = []
    /// The first prompt of the agent each new child workspace starts, by normalized path; taken when
    /// the agent starts, after the setup.
    @ObservationIgnored var agentTasks: [String: AgentTask] = [:]
    /// Tabs of the main checkout closed this run, the last one last: what ⇧⌘T brings back.
    @ObservationIgnored var closedMainTabs: [ClosedTab] = []
    /// Tabs of agents that removals closed, by trash batch: what the batch's Undo, or its stop, opens again.
    @ObservationIgnored var retiredTabs: [UUID: [RetiredTab]] = [:]
    /// Changes when a workspace is created or removed or its branch renamed, so a git refresh started
    /// before knows its list is old.
    @ObservationIgnored var workspaceGeneration = 0
    /// Full git refreshes started so far; each one's number orders the worktree lists they read.
    @ObservationIgnored var refreshesStarted = 0
    /// The number of the latest-started refresh whose worktree list is shown.
    @ObservationIgnored var shownRefresh = 0
    /// The project's Review, once it was made; it keeps notes and choices by the path of each copy.
    @ObservationIgnored weak var review: ReviewStore?
    /// The project's files: the tree, the file tabs and the language servers, once they were made.
    @ObservationIgnored package internal(set) weak var files: FilesStore?
    /// The conversations about the place's code, once they were made (``ask``).
    @ObservationIgnored var askStore: AskStore?
    /// Grows each time a menu or ⇧⌘A asks for the keyboard in the Ask panel's field; the window gives it.
    package internal(set) var askFieldRequests = 0
    /// True once the place's copies were first listed: a copy not among them since is gone.
    @ObservationIgnored var copiesWereListed = false

    static let log = DrakkarLog(.workspaces)

    init(project: Project, services: StoreServices, app: AppStore?, owner: ProjectStore? = nil) {
        var services = services
        services.folderWatcher = services.folderWatcher.serving(project: project.root)
        self.project = project
        self.services = services
        self.app = app
        self.owner = owner
        main = WorkspaceModel(path: project.root, isMain: true, branch: nil, folderName: project.name)
        let preferences = app?.preferences(for: project.root)
        setupCommand = preferences?.setupCommand
        languageServersAllowed = preferences?.languageServersAllowed ?? false
        branchFavourites = BranchFavourites(
            starred: Set(preferences?.favouriteBranches ?? []),
            unstarred: Set(preferences?.unstarredBranches ?? [])
        )
    }

    /// Takes what was saved about the project again, as its start does: a server's place once its server's word is
    /// read, any store after another client or machine changed it.
    func takeSavedPreferences() {
        guard let preferences = app?.preferences(for: project.root) else { return }
        setupCommand = preferences.setupCommand
        languageServersAllowed = preferences.languageServersAllowed
        let favourites = BranchFavourites(
            starred: Set(preferences.favouriteBranches),
            unstarred: Set(preferences.unstarredBranches)
        )
        if branchFavourites != favourites { branchFavourites = favourites }
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        stopWatching()
    }

    // MARK: - Derived

    /// Tabs in strip order: the main checkout's terminal tabs, then each workspace's in sidebar
    /// order, then custom tabs in the order they opened.
    package var orderedTabs: [TabModel] {
        let workspaceTabs = workspaces.flatMap { workspace in
            tabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
        }
        let known = Set(mainTabs.map(\.id) + workspaceTabs.map(\.id))
        return mainTabs + workspaceTabs + tabs.filter { !known.contains($0.id) }
    }

    /// Tabs shown in the strip.
    package var openTabs: [TabModel] {
        orderedTabs.filter(\.isOpen)
    }

    /// The tab shown in the work area.
    package var activeTab: TabModel? {
        activeTabID.flatMap(tab(id:))
    }

    /// Terminal tabs of the main checkout, open or in the background.
    ///
    /// Tabs another part of the app draws are not counted or listed under
    /// YOUR BRANCH.
    package var mainTabs: [TabModel] {
        tabs.filter { $0.workspacePath == main.path && $0.content == .panes }
    }

    /// The tab with `id`, open or in the background.
    package func tab(id: UUID) -> TabModel? {
        tabs.first { $0.id == id }
    }

    /// The terminal tab of a workspace that was shown last, or its first one.
    ///
    /// A workspace has one tab until a pane moves out of it into a tab of its own.
    package func tab(for workspace: WorkspaceModel) -> TabModel? {
        let own = tabs(for: workspace)
        return own.first { $0.id == lastTabIDs[workspace.path] } ?? own.first
    }

    /// The terminal tabs of a copy in strip order, open or in the background.
    package func tabs(for workspace: WorkspaceModel) -> [TabModel] {
        tabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
    }

    /// The working copy a tab runs in.
    package func workspace(of tab: TabModel) -> WorkspaceModel {
        workspace(at: tab.workspacePath) ?? main
    }

    /// The working copy at `path`: the main checkout, a workspace, an agent's copy or an external worktree;
    /// in a folder of several repositories, the workspace one of whose projects' worktrees is there too.
    package func workspace(at path: URL) -> WorkspaceModel? {
        if path == main.path { return main }
        return copies.first { $0.path == path } ?? groupWorkspace(withMemberAt: path)
    }

    /// Every working copy but the main checkout: workspaces, agents' copies, external worktrees.
    var copies: [WorkspaceModel] {
        workspaces + agentWorktrees.values.flatMap(\.self) + externalWorktrees
    }

    /// The agents' copies shown under `workspace`, in the order git lists them.
    package func agentWorktrees(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        agentWorktrees[workspace.path] ?? []
    }

    /// The most important status of the whole project, for its tab in the title bar.
    package var status: AgentStatus {
        AgentStatus.rollup(tabs.map(\.status))
    }

    /// The most important status of the main checkout's tabs.
    package var mainStatus: AgentStatus {
        AgentStatus.rollup(mainTabs.map(\.status))
    }

    /// The name of the main checkout's tabs and row: its branch, or the folder without git.
    ///
    /// A rebase detaches HEAD while it runs, so then it is the branch being rebased; `HEAD` only for a
    /// detached HEAD of the user's own, such as a checked-out tag. Git commands take the real
    /// ``WorkspaceModel/branch`` of ``main``, never this name.
    package var mainName: String {
        guard repository.isGit else { return project.name }
        return main.branch ?? inProgress?.branch ?? "HEAD"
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

    /// The second line of the workspace's row in the sidebar: a stopped merge or rebase before the agent's word.
    ///
    /// Review's header and agents keep ``note(for:)``, the agent's word.
    package func rowNote(for workspace: WorkspaceModel) -> String {
        guard setupNote(for: workspace) == nil, let stopped = workspace.stoppedOperation else {
            return note(for: workspace)
        }
        return Self.operationNote(stopped)
    }

    /// The second line of a workspace row with the agent its words are about, for a line that names it:
    /// `claude in backend · working`.
    package func noteNamingAgent(for workspace: WorkspaceModel) -> WorkspaceNote {
        let plain = { (text: String) in WorkspaceNote(agent: nil, text: text) }
        if let note = setupNote(for: workspace) { return plain(note) }
        let own = tabs(for: workspace)
        if own.count > 1 { return plain(note(forTabs: own, of: workspace)) }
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
        let text = pane.displayStatus.isBusy ? "\(pane.statusWord) · merged" : "merged"
        return WorkspaceNote(agent: pane.kind, text: text)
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
    private func setupNote(for workspace: WorkspaceModel) -> String? {
        if let creating = creatingWorkspaces.first(where: { $0.name == workspace.folderName }) { return creating.note }
        if let command = runningSetups[PathKey.normalized(workspace.path)] {
            return command.isEmpty ? "setting up" : "setting up · \(command)"
        }
        // A setup its server runs itself, for an agent there: the same words as the window's own.
        if let server = serverSetup(at: workspace.path) {
            if server.isFull { return "full setup…" }
            return server.command.isEmpty ? "setting up" : "setting up · \(server.command)"
        }
        if let group = groupSetupNote(at: workspace.path) { return group }
        // The agent runs on during a full setup: its "needs you" comes first.
        if let full = fullSetupNote(at: workspace.path), status(of: workspace) != .needsYou { return full }
        // Its agent starts after "Run this setup?"; until then the row reads as still being made.
        if waitsForApproval(workspace.path), tabs(for: workspace).isEmpty { return "creating…" }
        return nil
    }

    /// True while a workspace is still being made ready: its setup runs, or its agent waits for "Run this
    /// setup?"; its row has a grey ring and no counts.
    package func isPreparing(_ workspace: WorkspaceModel) -> Bool {
        let key = PathKey.normalized(workspace.path)
        guard runningSetups[key] == nil else { return true }
        if let server = serverSetup(at: workspace.path), !server.isFull { return true }
        let setsUp = waitsForApproval(workspace.path) || groupSetups[key]?.phase == .running
        return setsUp && tabs(for: workspace).isEmpty
    }

    /// The second line of a workspace row with several tabs: `needs you · 2 tabs`.
    private func note(forTabs own: [TabModel], of workspace: WorkspaceModel) -> String {
        let agents = own.compactMap(\.statusPane)
        var parts: [String] = []
        if !agents.isEmpty {
            let status = AgentStatus.rollup(agents.map(\.displayStatus))
            let starting = status == .working && agents.contains { $0.isStarting && $0.agentMissing == nil }
            // The red word is the one of the agent that set it, such as "not started" for a refused terminal.
            let failed = status.isFailure ? agents.first { $0.displayStatus.isFailure } : nil
            parts.append(starting ? "starting" : failed?.statusWord ?? status.word)
        }
        if workspace.isMerged { parts.append("merged") }
        parts.append("\(own.count) tabs")
        return parts.joined(separator: " · ")
    }

    /// The status of a workspace row: the most important of its tabs.
    package func status(of workspace: WorkspaceModel) -> AgentStatus {
        AgentStatus.rollup(tabs(for: workspace).map(\.status))
    }

    /// The second line of the main row: `uncommitted · 2 tabs`; untracked files alone do not count.
    ///
    /// A single tab is folded into the row, which then says the state alone: `uncommitted`, or nothing.
    package var mainNote: String {
        let count = mainTabs.count
        let state: String? =
            switch repository {
            case .git(hasCommits: false): "no commits yet"
            case .git where trackedChangeCount > 0, .multiRepo where trackedChangeCount > 0: "uncommitted"
            default: nil
            }
        if count == 1 { return state ?? "" }
        let tabsText = count == 0 ? "no tabs open" : "\(count) tabs"
        return [state, tabsText].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: - Mode and panels

    /// Switches the work area and shows the new mode's panel; a folder without repositories has no Review.
    package func show(_ mode: WorkMode) {
        guard mode != .review || repository.hasRepositories else { return }
        closeInbox()
        if mode != self.mode { isSidebarHidden = false }
        self.mode = mode
        app?.visibilityChanged()
        app?.scheduleSave()
    }

    /// Switches to the mode a rail button or its shortcut picked; picking the current mode shows or
    /// hides its panel.
    package func pick(_ mode: WorkMode) {
        if mode == self.mode, isInboxOpen {
            // Back to where the Inbox was opened from, with the panel as it was.
            closeInbox()
        } else if mode == self.mode {
            toggleSidebar()
        } else {
            show(mode)
        }
    }

    /// Shows or hides the Files panel (⇧⌘E) of the Workspaces mode; from another mode, goes to Workspaces with it shown.
    package func toggleFilesPanel() {
        if mode != .workspaces || isInboxOpen {
            show(.workspaces)
            isFilesPanelShown = true
        } else {
            isFilesPanelShown.toggle()
        }
    }

    /// Shows the Files panel (⇧⌘E), from another mode in Workspaces.
    package func showFilesPanel() {
        if mode != .workspaces || isInboxOpen { show(.workspaces) }
        isFilesPanelShown = true
    }

    /// Shows or hides the Ask panel of the Workspaces and Review modes; from another mode, goes to Workspaces with it
    /// shown, and from under the Inbox shows it.
    package func toggleAskPanel() {
        if mode == .workspaces || mode == .review, !isInboxOpen {
            isAskPanelShown.toggle()
        } else {
            showAskPanel()
        }
    }

    /// Shows the Ask panel of the Workspaces and Review modes; from another mode, in Workspaces.
    package func showAskPanel() {
        if mode == .workspaces || mode == .review { closeInbox() } else { show(.workspaces) }
        isAskPanelShown = true
    }

    /// Shows or hides the side panel (⌘B); Sessions and Backlog have none.
    package func toggleSidebar() {
        guard mode.hasPanel else { return }
        isSidebarHidden.toggle()
    }

    /// Opens or closes the Inbox over whatever the project shows (⌘8).
    package func toggleInbox() {
        if isInboxOpen { closeInbox() } else { openInbox() }
    }

    /// Opens the Inbox over whatever the project shows.
    package func openInbox() {
        guard !isInboxOpen, let window = app?.window(of: self) else { return }
        window.isInboxOpen = true
        app?.visibilityChanged()
    }

    /// Closes the Inbox: the project shows what it showed; a session in it goes on.
    package func closeInbox() {
        guard isInboxOpen, let window = app?.window(of: self) else { return }
        window.isInboxOpen = false
        app?.visibilityChanged()
    }

    /// Shows or hides the Git log; a folder without repositories has none.
    package func toggleGitLog() {
        guard repository.hasRepositories else { return }
        isGitLogOpen.toggle()
    }

    // MARK: - Lifecycle

    /// Reads the repository state and starts watching the folder.
    func load() async {
        await reloadWorkspaceSettings()
        await refreshRepository()
        await startWatching()
        // What changed on any machine while Drakkar was away goes now.
        app?.sharedFiles.filesChanged(in: self)
        await tellMergeStashes()
        // Subagents of an earlier run are gone: their clean copies have nothing left to give.
        let copies = subagentCopies().map(\.copy)
        if let app {
            let launch = app.subagentActivity.launchedAt
            let earlier = copies.filter { copy in
                // Without a date it may be this run's: kept rather than taken for over.
                madeAt(of: copy).map { $0 < launch } ?? false
            }
            app.subagentActivity.noteEarlierCopies(earlier.map(\.path))
        }
        scheduleSubagentCopyChecks(of: copies)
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
        isWatching = false
        watchTask?.cancel()
        refreshTask?.cancel()
        // A closed project removes nothing by itself: no window would show the notice or its Undo.
        mergeCheckTask?.cancel()
        subagentCheckTask?.cancel()
        agentFileCheckTask?.cancel()
        busyProcessWatch?.cancel()
        repositoryRetry?.cancel()
        repositoryRetry = nil
        projectsCheck?.cancel()
        projectsCheck = nil
        placeListWatch.forEach { $0.cancel() }
        placeListWatch = []
        folderWatchTasks.values.forEach { $0.cancel() }
        folderWatchTasks = [:]
        watchTask = nil
        refreshTask = nil
        mergeCheckTask = nil
        subagentCheckTask = nil
        agentFileCheckTask = nil
        busyProcessWatch = nil
        pendingMergeChecks = []
        pendingSubagentChecks = []
        pendingAgentFileChecks = []
    }

    /// Notes that ``AppStore`` began loading the project and placing its tabs.
    func startOpening() {
        isOpening = true
    }

    /// Notes that the project's tabs are placed, and wakes what waited for them.
    func finishOpening() {
        isOpening = false
        let waiters = openingWaiters
        openingWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Returns once the project's tabs are placed; at once for a project already open.
    func untilOpened() async {
        guard isOpening else { return }
        await withCheckedContinuation { openingWaiters.append($0) }
    }

    /// Stops every pane: the project is closing.
    func close() {
        isClosed = true
        // The machine stops following the list of a project no window shows.
        let (inventory, root) = (services.inventory, project.root)
        Task { await inventory.unfollow(root) }
        for member in members { member.close() }
        members = []
        askStore?.close()
        // Notes written while a place's server did not answer would go with its store: the tab's own too, for a
        // project that lives only on a server.
        app?.keepHeldNotes(of: (isServerPlace && home == nil ? [self] : []) + placeStores)
        for place in placeStores { place.close() }
        placeStores = []
        shownPlace = nil
        app?.agentsStopped(tabs.flatMap(\.orderedPanes))
        stopWatching()
        // Closed while it loaded: the layout went back to Welcome and must not open here.
        layoutToRestore = nil
        unplacedLayouts = []
        // Their notifications and notices would open nothing: the tabs come back with new ids.
        for tab in tabs { app?.forgetNotifications(of: tab) }
        tabs.removeAll()
        app?.inbox.noteAgentStatusChanged()
    }

    /// Goes on over `services`, made over the client that took the place of the one this store's server was reached
    /// through, as after the server was removed and added again: its tabs and panes stay, their sessions show through
    /// the new client, and its Files call the server through it.
    func take(_ services: StoreServices) {
        guard let old = self.services.server?.client, let client = services.server?.client else { return }
        let stores = [self] + members
        for store in stores { store.services = services }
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

    package init(agent: AgentKind?, text: String) {
        self.agent = agent
        self.text = text
    }
}
