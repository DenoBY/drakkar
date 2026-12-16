import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The services the stores call; the composition root passes the real ones, tests pass fakes.
package struct StoreServices: Sendable {
    /// The id of this Mac's host, which names this Mac's places; ``AppStore`` sets it from the ``LocalHost``
    /// it connects to.
    package internal(set) var thisMacId = HostID(rawValue: "this-mac")
    /// The server whose place these services reach, and the client of its host; `nil` for this Mac's
    /// (``onServer(_:client:home:)``).
    package internal(set) var server: (id: HostID, client: HostClient)?
    /// The home folder of the user of ``server``.
    package internal(set) var serverHome: URL?
    package var git: any GitClient
    /// Runs every `git fetch`: coalesces overlapping ones and remembers when each repository was fetched.
    package internal(set) var fetcher: RepositoryFetcher
    package var worktrees: any WorktreeManager
    /// Runs each agent: finds its program, starts its sessions and reads its own status line.
    package var adapters: AgentAdapterSet
    package var hookServer: any HookServer
    package var sessions: any SessionStore
    package var settings: any SettingsStore
    package var appState: any AppStateStore
    package var notifier: any Notifier
    /// Follows the app's own data, such as automations and the Inbox.
    package var fileWatcher: any FileWatcher
    /// Follows the folders of projects on their machine: `files.watch` of its host.
    package var folderWatcher: any FolderWatcher
    /// Tells whether files and folders exist.
    package var files: any FileProbe
    /// Reads and writes the files of the projects' workspace settings on their machine.
    package var workspaceSettings: any WorkspaceSettingsStore
    /// Environment the panes inherit, for the proxy exceptions of the launchers.
    package var environment: [String: String]
    /// Plays the sound of a notice shown inside the app: a macOS sound by name or a file of the user's.
    package var playSound: @Sendable (NotificationSound) -> Void
    /// Lets an agent typed in a shell pane report to it; `nil` leaves shells as they are.
    package var shellIntegration: ShellIntegration?
    /// Lists and classifies the repository's worktrees, and forgets one whose folder is gone, on its machine.
    package var inventory: any WorktreeInventory
    /// Finds what keeps worktrees busy on their machine; it walks every process of the user, so it is asked on
    /// demand.
    package var occupancy: any WorktreeOccupancy
    /// The flows on disk; `nil` runs the agents without flows.
    package var flowStore: (any FlowStore)?
    /// Where this Mac's host builds the flows' plugins and the projects' plugin folders; `nil` passes no `--plugin-dir`.
    package var flowPlugins: (any FlowPlugins)?
    /// Imports plugins, agents and skills into flows and exports flows; `nil` offers neither.
    package var flowImports: (any FlowPluginImports)?
    /// Keeps the projects' backlogs between launches; `nil` keeps them only while Drakkar runs.
    package var backlog: (any BacklogStorage)?
    /// Keeps what Drakkar knows about each project between launches; `nil` keeps it only while Drakkar runs.
    package var preferences: (any ProjectPreferencesStorage)?
    /// Reads the command line of the program running in a pane of this Mac, for "Close the pane?": this Mac's
    /// process table, as its host reads it.
    package var commandLines: any ProcessCommandLines
    /// Finds and stops what agents left running in a worktree Delete removes, on its machine.
    package var leftBehind: any LeftBehindProcesses
    /// Carries the edits of the copies' own agent files to and from their bases.
    package var agentFiles: any AgentFilesSyncing
    /// Tells what new workspaces miss and which agent files git ignores, and fills agents' copies.
    package var workspaceFiles: any WorkspaceFileTools
    /// True when the first New workspace of a project never set up asks "Set up workspaces for …?";
    /// off in tests, so their New workspace makes the workspace at once.
    package var asksFirstWorkspaceSetup: Bool
    /// The last setup and teardown run of each workspace, for `workspace_settings`.
    package var workspaceRuns: any WorkspaceRunRecording
    /// This Drakkar's support folder, which agents' copies name in their marker; `nil` takes every copy
    /// for this Drakkar's.
    package var supportFolder: URL?
    /// What the agents' adapters tell about their files, copies and locks.
    package var agents: AgentRegistry
    /// Makes a folder of Drakkar's own, with what leads to it.
    package var createFolder: @Sendable (URL) throws -> Void
    /// Automations, connections and the Inbox; `nil` leaves those stores empty.
    package var automations: AutomationServices?
    /// Builds what a store of a server's place reads and changes there, over the server's host; `nil` keeps
    /// servers' places out of the windows.
    package var serverParts: (@MainActor @Sendable (ServerPlace) -> MachineParts)?
    /// What the screens of a server's place call there; `nil` for this Mac's, whose screens have their own.
    package internal(set) var screens: PlaceScreens?
    /// Keeps what this Mac last knew of each server, for while it does not answer; `nil` keeps nothing.
    package var machineCache: (any MachineCacheStoring)?
    /// Shows the terminals of servers' sessions in panes; `nil` leaves a server's pane without one.
    package var serverTerminals: (any ServerTerminals)?
    /// Reads what the servers that sync connections get; `nil` syncs nothing.
    package var connectionsSource: (any ConnectionsSourceReading)?
    /// What the proxy of the agents takes; `nil` leaves the machines' agents without one from Drakkar.
    package var agentProxy: AgentProxyServices?
    /// This Mac's agent of a kind as a move of a workspace reaches it, given its program of Settings and the proxy
    /// Drakkar sets for this Mac's agents, which its update downloads through; `nil` leaves this Mac's agents out of
    /// moves, which then check only a server's.
    package var thisMacMoveAgent:
        (@Sendable (_ kind: AgentKind, _ configuredPath: String?, _ proxy: AgentProxy?) -> (any MoveAgent)?)?

    package init(
        git: any GitClient,
        worktrees: any WorktreeManager,
        adapters: AgentAdapterSet,
        hookServer: any HookServer,
        sessions: any SessionStore,
        settings: any SettingsStore,
        appState: any AppStateStore,
        notifier: any Notifier,
        fileWatcher: any FileWatcher,
        folderWatcher: any FolderWatcher,
        files: any FileProbe,
        workspaceSettings: any WorkspaceSettingsStore,
        agentFiles: any AgentFilesSyncing,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        playSound: @escaping @Sendable (NotificationSound) -> Void = { _ in },
        shellIntegration: ShellIntegration? = nil,
        inventory: any WorktreeInventory,
        occupancy: any WorktreeOccupancy,
        flowStore: (any FlowStore)? = nil,
        flowPlugins: (any FlowPlugins)? = nil,
        flowImports: (any FlowPluginImports)? = nil,
        backlog: (any BacklogStorage)? = nil,
        preferences: (any ProjectPreferencesStorage)? = nil,
        commandLines: any ProcessCommandLines,
        leftBehind: any LeftBehindProcesses,
        workspaceFiles: (any WorkspaceFileTools)? = nil,
        asksFirstWorkspaceSetup: Bool = false,
        workspaceRuns: any WorkspaceRunRecording = WorkspaceRunCache(send: nil),
        supportFolder: URL? = nil,
        agents: AgentRegistry = AgentDefinitions.known.registry,
        createFolder: @escaping @Sendable (URL) throws -> Void = StoreServices.createFolder(at:),
        automations: AutomationServices? = nil
    ) {
        self.automations = automations
        self.agents = agents
        self.createFolder = createFolder
        self.git = git
        fetcher = RepositoryFetcher(git: git)
        self.worktrees = worktrees
        self.adapters = adapters
        self.hookServer = hookServer
        self.sessions = sessions
        self.settings = settings
        self.appState = appState
        self.notifier = notifier
        self.fileWatcher = fileWatcher
        self.folderWatcher = folderWatcher
        self.files = files
        self.workspaceSettings = workspaceSettings
        self.environment = environment
        self.playSound = playSound
        self.shellIntegration = shellIntegration
        self.inventory = inventory
        self.occupancy = occupancy
        self.flowStore = flowStore
        self.flowPlugins = flowPlugins
        self.flowImports = flowImports
        self.backlog = backlog
        self.preferences = preferences
        self.commandLines = commandLines
        self.leftBehind = leftBehind
        self.agentFiles = agentFiles
        self.workspaceFiles =
            workspaceFiles
            ?? LocalWorkspaceFileTools(
                git: git,
                settings: workspaceSettings
            )
        self.asksFirstWorkspaceSetup = asksFirstWorkspaceSetup
        self.workspaceRuns = workspaceRuns
        self.supportFolder = supportFolder
    }

    /// Makes the folder `url` with what leads to it.
    nonisolated static func createFolder(at url: URL) throws {
        try FolderMaker().make(at: url)
    }
}

/// Whether the project folder is a git repository, or a folder of several.
package enum RepositoryState: Sendable, Hashable {
    /// Not checked yet.
    case unknown
    /// A plain folder with no repository on its first level: no workspaces, review or Git log.
    case plainFolder
    /// A repository; workspaces need at least one commit.
    case git(hasCommits: Bool)
    /// A folder whose first level holds repositories, which is itself a repository or a plain folder:
    /// one project of several.
    case multiRepo(MultiRepoRoot)

    /// True when the root folder is itself a repository: git runs in it.
    package var isGit: Bool {
        rootHasCommits != nil
    }

    /// True for a repository or a folder of repositories: workspaces, Review and the Git log are on.
    package var hasRepositories: Bool {
        switch self {
        case .git, .multiRepo: true
        case .unknown, .plainFolder: false
        }
    }

    /// True for a folder of several repositories: its git actions run in each of them.
    package var isMultiRepo: Bool {
        if case .multiRepo = self { return true }
        return false
    }

    /// Whether the root repository has a commit; `nil` when the root folder is no repository or not
    /// checked yet.
    package var rootHasCommits: Bool? {
        switch self {
        case .git(let hasCommits): hasCommits
        case .multiRepo(let root): root.rootHasCommits
        case .unknown, .plainFolder: nil
        }
    }

    /// The repositories of a folder of several, the root first when it is one; empty otherwise.
    package var projects: [RootProject] {
        if case .multiRepo(let root) = self { return root.projects }
        return []
    }

    /// The state once the root repository's first commit is made.
    var withRootCommit: RepositoryState {
        switch self {
        case .git: return .git(hasCommits: true)
        case .multiRepo(var root) where root.rootHasCommits != nil:
            root.rootHasCommits = true
            return .multiRepo(root)
        default: return self
        }
    }
}

/// A folder whose first level holds git repositories.
package struct MultiRepoRoot: Sendable, Hashable {
    /// The repositories: the root first when it is one, then those on its first level by name.
    package var projects: [RootProject]
    /// Whether the root repository has a commit; `nil` when the root is a plain folder.
    package var rootHasCommits: Bool?

    package init(projects: [RootProject], rootHasCommits: Bool?) {
        self.projects = projects
        self.rootHasCommits = rootHasCommits
    }
}

/// One repository of a folder of several.
package struct RootProject: Sendable, Hashable {
    /// The folder's name, which names the project.
    package var name: String
    package var path: URL
    /// True for the root folder itself.
    package var isRoot: Bool

    package init(name: String, path: URL, isRoot: Bool) {
        self.name = name
        self.path = path
        self.isRoot = isRoot
    }
}

/// The area the window shows: each mode replaces the whole work area (⌘1 Workspaces, ⌘2 Sessions, ⌘3 Backlog, Review from View › Review).
///
/// The raw value is saved with the project; a value this Drakkar does not know opens Workspaces.
package enum WorkMode: String, Sendable, Hashable, CaseIterable {
    case workspaces
    case sessions
    /// The changes of one copy; a folder without git has none.
    case review
    /// The project's backlog of tasks.
    case backlog

    /// Whether the mode has a side panel next to the rail; Sessions and Backlog fill the window.
    package var hasPanel: Bool {
        switch self {
        case .workspaces, .review: true
        case .sessions, .backlog: false
        }
    }
}

/// A name being edited in place.
package enum RenameTarget: Sendable, Hashable {
    case workspace(URL)
    /// A tab, in its button in the strip.
    case tab(UUID)
    /// A tab, in its row in the sidebar.
    case tabRow(UUID)
}

/// What a new workspace starts from (the New workspace form).
///
/// Setup, teardown and the copied files are not part of it: they are the project's workspace settings.
package struct NewWorkspaceRequest: Sendable, Hashable {
    /// The branch type chosen in the form, such as `feature`; `nil` for a branch without one.
    package var branchType: String?
    /// What the user typed for the branch; `BranchName.compose` makes the branch of it. `nil` or
    /// blank names the branch after the folder, `ws-N`.
    package var branchName: String?
    /// Branch or commit to start from, `nil` for the main branch.
    package var base: String?
    /// What starts in the new tab.
    package var agent: AgentKind
    /// The projects of a folder of several repositories the workspace takes, each with its base; empty in
    /// a project of one repository.
    package var projects: [GroupProject]
    /// What the workspace is made to do, kept in its marker; the form has no field for it.
    package var task: String?
    /// The workspace this one is made from, `nil` for the main checkout; the marker keeps it.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The agent that asked, for an agent's child workspace: it waits for the child once its turn is over.
    package var requester: AgentRequester
    /// True when the agent's tab opens in the background, named after the workspace, with `task`
    /// already sent: an agent's child workspace.
    package var startsWithTask: Bool
    /// True for a trial workspace of `try_workspace_setup`: no agent starts and nothing asks "Run this
    /// setup?"; its marker says so.
    package var setupTrial = false
    /// The number of the backlog task the workspace is made for; the task goes in progress there once it
    /// is made, also after "Set up workspaces?" answered.
    package var backlogTask: Int?

    package init(
        branchType: String? = nil,
        branchName: String? = nil,
        base: String? = nil,
        agent: AgentKind = .defaultAgent,
        projects: [GroupProject] = [],
        task: String? = nil,
        parent: URL? = nil,
        parentBranch: String? = nil,
        createdBy: WorkspaceCreator = .user,
        requester: AgentRequester = AgentRequester(),
        startsWithTask: Bool = false,
        backlogTask: Int? = nil
    ) {
        self.branchType = branchType
        self.branchName = branchName
        self.base = base
        self.agent = agent
        self.projects = projects
        self.task = task
        self.parent = parent
        self.parentBranch = parentBranch
        self.createdBy = createdBy
        self.requester = requester
        self.startsWithTask = startsWithTask
        self.backlogTask = backlogTask
    }
}

/// A project of a folder of several repositories in a New workspace request: it gets a worktree in the
/// workspace's folder.
package struct GroupProject: Sendable, Hashable {
    /// Root of the project's main checkout: the folder itself or a repository on its first level.
    package var projectRoot: URL
    /// Branch or commit its worktree starts from, `nil` for the branch of its main checkout.
    package var base: String?
    /// The worktree of that project the new one is made from, `nil` for its main checkout.
    package var parent: URL?
    /// The branch of `parent` at creation.
    package var parentBranch: String?

    package init(projectRoot: URL, base: String? = nil, parent: URL? = nil, parentBranch: String? = nil) {
        self.projectRoot = projectRoot
        self.base = base
        self.parent = parent
        self.parentBranch = parentBranch
    }
}

/// A workspace being created: its row says "creating…".
package struct PendingWorkspace: Sendable, Hashable, Identifiable {
    package let id: UUID
    /// The folder name, empty until the next free `ws-N` comes back.
    package var name: String
    package var agent: AgentKind
    /// How far copying files into it has got; `nil` before the first report.
    package var progress: CopyProgress?
    /// The workspace it is made under, as its request names it; `nil` for a top-level one.
    package var parent: URL?
    /// The name its row shows once made, such as `login-form`; `nil` shows the folder name.
    package var title: String?
    package var createdBy: WorkspaceCreator
    /// The agent that asked for it, which waits for it.
    package var requester: AgentRequester
    /// The first line of its setup while that runs, empty for a setup without one; `nil` while files
    /// are copied.
    package var setupCommand: String?

    package init(
        id: UUID = UUID(),
        name: String = "",
        agent: AgentKind,
        progress: CopyProgress? = nil,
        parent: URL? = nil,
        title: String? = nil,
        createdBy: WorkspaceCreator = .user,
        requester: AgentRequester = AgentRequester()
    ) {
        self.id = id
        self.name = name
        self.agent = agent
        self.progress = progress
        self.parent = parent
        self.title = title
        self.createdBy = createdBy
        self.requester = requester
    }

    /// The name of its row: the branch name asked for, else the folder name.
    package var rowName: String {
        title.flatMap { $0.isEmpty ? nil : $0 } ?? name
    }

    /// The second line of its row, with the files copied so far: `creating… 120 files · 4 MB`.
    package var note: String {
        guard let progress, progress.files > 0 else { return "creating…" }
        let size = ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file)
        return "creating… \(progress.files) files · \(size)"
    }
}

/// Why ``ProjectStore/createWorkspace(_:)`` made no workspace.
package enum WorkspaceCreationFailure: Error {
    /// The project is not a git repository.
    case notARepository
    /// The repository has no commits, so a worktree has nothing to check out.
    case needsFirstCommit
    /// The branch the request names cannot be used, or another creation running is taking it.
    case branchName(BranchNameProblem)
    /// Where workspaces live or the next free name could not be read.
    case unavailable(String)
    /// Git or the file system refused; the error card's text.
    case refused(WorkspaceCreationError)

    /// One sentence on what went wrong.
    @MainActor package var message: String {
        switch self {
        case .notARepository: "The project is not a git repository."
        case .needsFirstCommit: "The repository has no commits yet."
        case .branchName(let problem): problem.message
        case .unavailable(let message): message
        case .refused(let error): [error.explanation, error.gitMessage].compactMap(\.self).joined(separator: " ")
        }
    }
}

/// A workspace that could not be created; the card takes the place of its row.
package struct WorkspaceCreationError: Sendable, Hashable {
    /// The name that was tried.
    package var name: String
    /// One sentence for people: what happened and that nothing was left behind.
    package var explanation: String
    /// Git's own message, shown in mono.
    package var gitMessage: String?
    /// The name to offer instead: `Use ws-5`.
    package var suggestedName: String
    package var agent: AgentKind
    package var request: NewWorkspaceRequest
    /// Worktrees a failed workspace of several repositories made and could not remove again; each stays as an
    /// ordinary workspace of its project ("Delete it…", "Keep it").
    package var leftBehind: [URL] = []
    /// What git refused, which decides what the card offers: the next name, or the same one again.
    package var cause: WorkspaceRefusalCause = .other

    /// What the card calls the workspace: in a folder of several repositories the typed name, which
    /// ``suggestedName`` follows, since the folder is `ws-N` whatever the branch; else the name tried.
    package var shownName: String {
        guard !request.projects.isEmpty, let typed = request.branchName.map({ BranchName.slug(from: $0) }),
            !typed.isEmpty
        else { return name }
        return typed
    }
}

/// What made git refuse a new workspace.
package enum WorkspaceRefusalCause: Sendable, Hashable {
    /// The name or its branch: taken, checked out in another folder, or not a usable name. Only another name
    /// helps (`Use ws-5`).
    case name
    /// Anything else, such as a failing hook or a folder that could not be made: the same name may work once
    /// it is fixed (`Try again`).
    case other
}

/// What the close dialog asks about.
package struct CloseRequest: Sendable, Hashable {
    /// Busy tabs being closed.
    package var tabIDs: [UUID]
    /// Set when one pane of a split is closed rather than a tab; it cannot keep running alone.
    package var paneID: UUID?
    /// The missing copy whose tabs close for Forget; its agents cannot keep running without a row.
    package var forgetting: URL?
}

/// What "Close the pane?" asks about: a shell pane with a program running in front of the shell.
package struct PaneCloseRequest: Sendable, Hashable {
    package var tabID: UUID
    package var paneID: UUID
    /// The program's command line without its folder, such as `nvim src/main.py`; `nil` when it
    /// could not be read.
    package var program: String?
}

/// The programs running in front of the shells of one tab.
package struct TabPrograms: Sendable, Hashable {
    package var tabID: UUID
    /// Command lines without their folder, in pane order, such as `npm run dev`.
    package var names: [String]
    /// Programs whose command line could not be read.
    package var unnamed: Int

    /// The number of programs, named or not.
    package var count: Int { names.count + unnamed }
}

/// What "Close the tab?" and "Close 2 tabs with running programs?" ask about: tabs with programs
/// running in their shells, where closing stops them.
package struct TabCloseRequest: Sendable, Hashable {
    /// Where the question comes from, which sets its title.
    package enum Origin: Sendable, Hashable {
        /// × on a tab, or Close tab in its menu.
        case tab
        /// Close other tabs.
        case otherTabs
    }

    package var tabs: [TabPrograms]
    package var origin: Origin
    /// The busy tabs Close other tabs also closes: the close dialog asks about them after this answer.
    package var then: CloseRequest?
}

/// What runs in a pane's terminal when ⌘W is pressed, as the terminal tells it.
package enum PaneForeground: Sendable, Hashable {
    /// The shell waits at its prompt, or nothing runs any more: closing interrupts nothing.
    case prompt
    /// A program runs in front of the shell; its pid when the terminal knows it.
    case program(pid: Int32?)
    /// A program runs in front of the shell of a server's session, as its host told: its command line, `nil` when the
    /// host could not read it. The helper that shows the session here is none.
    case serverProgram(String?)
}

/// The user's answer in the close dialog.
package enum CloseAnswer: Sendable, Hashable {
    /// Close the tab; the agent goes on and the sidebar keeps its row.
    case keepRunning
    /// Stop the agent and close.
    case stop
    case cancel
}

/// A dialog the project window shows.
package enum ProjectDialog: Sendable, Hashable {
    case close(CloseRequest)
    /// "Close the pane?": a program runs in it, and closing stops it.
    case closePane(PaneCloseRequest)
    /// "Close the tab?": programs run in its shells, and closing stops them.
    case closeTabs(TabCloseRequest)
    /// New workspace in a repository without commits: commit first.
    case firstCommit(agent: AgentKind, request: NewWorkspaceRequest)
    /// "Set up workspaces for …?": the first New workspace of a project never set up.
    case setUpWorkspaces(WorkspaceSetupQuestion)
}

/// "Set up workspaces for …?", asked before the first workspace of a project never set up is made.
package struct WorkspaceSetupQuestion: Sendable, Hashable {
    /// The New workspace that asked; Nothing to set up makes it, and so does Done after Set up….
    package var request: NewWorkspaceRequest
    /// The usual heavy untracked folders and files a new workspace would not get, for "Not copied yet".
    package var notCopied: [NotCopiedEntry]

    package init(request: NewWorkspaceRequest, notCopied: [NotCopiedEntry]) {
        self.request = request
        self.notCopied = notCopied
    }
}

/// The user's answer to "Set up workspaces for …?".
package enum WorkspaceSetupAnswer: Sendable, Hashable {
    /// Nothing to set up: the project counts as set up, and the workspace is made.
    case nothing
    /// Set up…: Workspace settings open; the workspace is made after their Done.
    case setUp
    /// Ask the agent: an agent sets the project up; no workspace is made.
    case askAgent
}

/// A notice for the bottom right of the window.
package enum ProjectNotice: Sendable, Hashable {
    /// `git init` ran; offers Commit….
    case gitInitialized(branch: String)
    /// Something went wrong that has no place of its own.
    case failure(title: String, detail: String)
    /// Something done that has no place of its own.
    case done(title: String, detail: String)
    /// Fetch and refresh of the Git log could not fetch: a line per remote that failed, `Couldn’t fetch origin:
    /// Could not resolve host: github.com`, after `api · ` in a folder of several repositories.
    case fetchFailed(lines: [String])
    /// Merge, Rebase or Cherry-pick of the Git log stopped in the main checkout and waits: `Merge stopped on
    /// conflicts`, with Resolve in Commit.
    case operationStopped(GitOperation)
    /// Drakkar removed an agent's child workspace merged into its parent: `login-form merged into
    /// login-redirect · removed`, with Undo while its folders are in the trash. `into` is the name of the
    /// target, by which the history finds the merge it follows.
    case removedMerged(title: String, into: String, undo: DeleteUndo)
    /// Clean up moved an agent row's clean copies to the trash: `Deleted 28 clean agent worktrees`,
    /// with the copies that changed since the confirmation and stayed, and Undo while they are there.
    case removedCopies(title: String, detail: String?, undo: DeleteUndo)
    /// What a rename in the Files tree did to the references of what it renamed.
    case fileRename(FileRenameOutcome)
    /// What Send to <machine> of the Files tree did.
    case filesSent(FilesSentNotice)
    /// Git › Add to .gitignore or Add to .git/info/exclude of the Files tree wrote its line.
    case ignoreAdded(IgnoreAddedNotice)
}

/// What a rename in the Files tree did to the references of what it renamed, as a reply to the user's own action.
package struct FileRenameOutcome: Sendable, Hashable {
    /// The dot: done, an edit that failed, or a server that had no part in it.
    package var tone: NoticeMessage.Tone
    /// `Updated 7 references in 3 files`.
    package var title: String
    /// `conn.py → link.py`.
    package var text: String
    /// Why a server had no part in it, a line each: `pyright did not answer in 5 s`.
    package var note: String?
    /// The edits that failed, red lines: `tests/test_conn.py: changed on disk`.
    package var alert: String?

    package init(tone: NoticeMessage.Tone, title: String, text: String, note: String? = nil, alert: String? = nil) {
        self.tone = tone
        self.title = title
        self.text = text
        self.note = note
        self.alert = alert
    }

    /// How long it stays: a plain success goes sooner, anything to read stays.
    package var lifetime: NoticeLifetime {
        tone == .done ? .reply : .standard
    }
}
