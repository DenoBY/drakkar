import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host's scheduler of automations works with that only its machine knows; the composition root fills it in,
/// tests with fakes.
package struct AutomationRunnerParts: Sendable {
    /// The host's data folder, where the automations and what they leave are.
    package var folder: URL
    /// How each agent runs without a terminal.
    package var agents: [AgentKind: any AgentHeadlessRunning]
    /// The variables each agent's session sets, which a script does not inherit.
    package var sessions: [SessionVariables]
    /// The connections the runs reach, and their secrets.
    package var connections: any AutomationConnectionSource
    /// Runs the scripts.
    package var processes: any ProcessRunner
    /// Runs each run in a process of its own that outlives the scheduler, as a server's daemon does; `nil` runs them
    /// in the scheduler's process, as the Mac's background program does.
    package var runProcesses: (any AutomationRunProcesses)?
    /// What the agents run by themselves as they load a skill's text.
    package var loading: any FlowLoadCommands
    /// The machine's SHA-256.
    package var hashing: SHA256Source
    /// Watches folders, `nil` on a machine that cannot.
    package var watcher: (any FolderWatcher)?
    /// Moves a deleted file to where the machine keeps what was deleted.
    package var trash: AutomationTrash
    /// A name lowercased and folded to Latin as far as the machine can, for a new folder's name.
    package var fold: @Sendable (String) -> String
    /// Posts a banner, by the user's switches for banners; a machine without banners posts none.
    package var banners: @Sendable (AutomationBanner) async -> Void
    /// The processes a run left behind, which a stopped or failed run's mark finds.
    package var leftBehind: any LeftBehindProcesses
    /// Every process of the machine, to look for what a crashed run left.
    package var allPIDs: @Sendable () -> Set<Int32>
    /// The user's environment, read only when there is something to run; `nil` when the shell gave none.
    package var resolveEnvironment: @Sendable () async -> [String: String]?
    /// Whether a window is there to tell the user of what happened, which keeps the scheduler from banners.
    package var appIsRunning: @Sendable () -> Bool
    /// Whether the machine's scheduler is alive.
    ///
    /// A record of a run under way counts only then, as a crash leaves it. The daemon is its own scheduler; on the Mac
    /// it is the background program.
    package var schedulerIsAlive: @Sendable () -> Bool
    /// The path of each agent's program the user set, read afresh for each run.
    package var agentPrograms: @Sendable () async -> [AgentKind: String]
    /// The path of Drakkar's own program, which the agents' subcommands start from.
    package var program: String
    package var now: @Sendable () -> Date
    /// The time the machine has been awake since a moment of its own, by a clock that stops while it sleeps: the runs'
    /// limit counts it.
    package var awake: @Sendable () -> Duration
    /// Whether the machine is fully awake: a scheduled run waits out a Mac's dark wake.
    package var wake: any WakeState
    package var calendar: Calendar
    /// The zone the schedules read when no Mac's clock is kept: the machine's own.
    package var timeZone: TimeZone
    /// True on a server: its schedules read the clock of the Mac (`automation.setTimeZone`), its own only until a Mac
    /// told it.
    package var readsMacClock = false
    package var log: DrakkarLog

    package init(
        folder: URL,
        agents: [AgentKind: any AgentHeadlessRunning],
        sessions: [SessionVariables],
        connections: any AutomationConnectionSource,
        processes: any ProcessRunner,
        runProcesses: (any AutomationRunProcesses)? = nil,
        loading: any FlowLoadCommands,
        hashing: @escaping SHA256Source,
        watcher: (any FolderWatcher)?,
        trash: @escaping AutomationTrash,
        fold: @escaping @Sendable (String) -> String,
        banners: @escaping @Sendable (AutomationBanner) async -> Void,
        leftBehind: any LeftBehindProcesses,
        allPIDs: @escaping @Sendable () -> Set<Int32>,
        resolveEnvironment: @escaping @Sendable () async -> [String: String]?,
        appIsRunning: @escaping @Sendable () -> Bool,
        schedulerIsAlive: @escaping @Sendable () -> Bool = { true },
        agentPrograms: @escaping @Sendable () async -> [AgentKind: String] = { [:] },
        program: String,
        now: @escaping @Sendable () -> Date = { Date() },
        awake: @escaping @Sendable () -> Duration = AutomationRunnerParts.suspendingAwake,
        wake: any WakeState = AlwaysAwake(),
        calendar: Calendar = Calendar(identifier: .gregorian),
        timeZone: TimeZone = .current,
        log: DrakkarLog
    ) {
        self.folder = folder
        self.agents = agents
        self.sessions = sessions
        self.connections = connections
        self.processes = processes
        self.runProcesses = runProcesses
        self.loading = loading
        self.hashing = hashing
        self.watcher = watcher
        self.trash = trash
        self.fold = fold
        self.banners = banners
        self.leftBehind = leftBehind
        self.allPIDs = allPIDs
        self.resolveEnvironment = resolveEnvironment
        self.appIsRunning = appIsRunning
        self.schedulerIsAlive = schedulerIsAlive
        self.agentPrograms = agentPrograms
        self.program = program
        self.now = now
        self.awake = awake
        self.wake = wake
        self.calendar = calendar
        self.timeZone = timeZone
        self.log = log
    }

    /// The awake time of the system's `SuspendingClock`, which stops while the machine sleeps.
    package static let suspendingAwake: @Sendable () -> Duration = {
        awakeOrigin.duration(to: SuspendingClock.now)
    }

    private static let awakeOrigin = SuspendingClock.now

    var places: AutomationPlaces { AutomationPlaces(folder: folder) }

    /// The automations' folders, read and written as on any side.
    func store() -> FileAutomationStore {
        FileAutomationStore(
            places: places,
            loading: loading,
            hashing: hashing,
            watcher: watcher,
            fold: fold,
            trash: trash,
            now: now
        )
    }
}

/// What a run's start and end tell the engine: the machine stays awake while one runs, and the clients that were
/// away read what it left in the journal of notices.
package struct AutomationRunnerNews: Sendable {
    /// Told at a run's start (`true`) and end (`false`).
    package var running: @Sendable (_ run: UUID, _ isRunning: Bool) async -> Void
    /// Posts a notice for the clients, which replaces the one standing of its subject.
    package var post: @Sendable (HostNotice) async -> Void
    /// Dismisses the notice standing of a subject, such as a question that was answered.
    package var dismiss: @Sendable (_ subject: String) async -> Void

    package init(
        running: @escaping @Sendable (_ run: UUID, _ isRunning: Bool) async -> Void,
        post: @escaping @Sendable (HostNotice) async -> Void,
        dismiss: @escaping @Sendable (_ subject: String) async -> Void
    ) {
        self.running = running
        self.post = post
        self.dismiss = dismiss
    }

    /// Tells nobody, as a test of the runner alone does.
    package static let none = AutomationRunnerNews(running: { _, _ in }, post: { _ in }, dismiss: { _ in })
}
