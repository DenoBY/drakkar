import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// `FileProbe` on the real disk, as the host reads it; a test can act before an answer or make a path unknown.
final class DiskFileProbe: FileProbe, Sendable {
    /// Runs before each answer, with the path asked about: what changes there changes while the caller waits.
    let beforeAnswer = Mutex<(@Sendable (URL) async -> Void)?>(nil)
    /// The normalized paths the machine cannot tell of, as without a connection.
    let unknown = Mutex<Set<String>>([])

    func kind(of url: URL) async throws(FileProbeError) -> FileKind? {
        if let hook = beforeAnswer.withLock({ $0 }) { await hook(url) }
        if unknown.withLock({ $0.contains(PathKey.normalized(url)) }) { throw .unknown }
        return DiskFiles.kind(of: url)
    }

    func nestedRepositories(in folder: URL) async -> [URL] {
        HostFileProbe.byName(NestedRepositories.firstLevel(in: folder))
    }
}

/// Repositories on disk opened in one app store on the real git client, the real worktree manager,
/// inventory and occupancy; workspaces go to `~/.drakkar/worktrees` of a home inside the temporary
/// folder, and Claude Code's session registry is a folder there too.
@MainActor
final class DiskWorkspaces {
    static let environment: [String: String] = {
        var environment = TestEnvironment.inherited
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test Author"
        environment["GIT_AUTHOR_EMAIL"] = "author@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test Author"
        environment["GIT_COMMITTER_EMAIL"] = "author@example.com"
        return environment
    }()

    /// The temporary folder with symlinks resolved, as git prints it.
    let base: URL
    /// What the app's Inbox runs on; `nil` without one.
    private let automations: AutomationServices?
    let runner = SystemProcessRunner(environment: DiskWorkspaces.environment)
    let client: CLIGitClient
    let claudeHome: ClaudeFolders
    let appState = FakeAppState()
    /// What the host keeps of each project, which outlives a relaunch as the app state does.
    let preferences = FakePreferences()
    let settings = FakeSettings()
    /// Finds `claude` at `/bin/claude` until a test says it is missing.
    let locator = FakeLocator()
    private(set) var app: AppStore
    /// Hands what a test plays into the app, and a hook server's hooks, to this Mac's in-process host.
    private(set) var played: EngineHookRelay
    private var relaunched: [EngineHookRelay] = []
    private(set) var center: ReviewCenter
    /// The agents' terminals as Review reaches them; none until a test says.
    let terminals = AgentTerminals()
    /// The time of the app and of this Mac's host: the real one until a test sets it.
    let clock: TaskClock
    /// How long this Mac's host waits, and how often it checks, for the agents' turns.
    private let turns: AgentTurnTimings
    /// The services' hook server and sessions, process runner and file watcher; silent fakes, the
    /// harness's runner and a watcher that never reports unless a test passes its own.
    private let claude: ClaudeDoubles
    private let serviceRunner: any ProcessRunner
    private let fileWatcher: any FileWatcher
    /// What the stores see of the disk.
    let files = DiskFileProbe()
    /// Whether the stores reach git through this Mac's in-process host, as the app does, rather than directly.
    private let gitThroughHost: Bool
    /// What tells the app's port ledger which ports are in use, and the blocks it gives out.
    private let portProbe: any PortProbe
    private let portAllocator: PortBlockAllocator
    /// Renames folders into the trash and back for the app's worktree manager.
    private let mover: WorktreeTrash.Mover
    /// The app's worktree manager, which lets a test step in before each removal.
    private(set) var removals: RemovalSpy
    /// The app's finder of what agents left running, which lets a test step in after each stop.
    let leftBehind = LeftBehindSpy()
    /// The app's check of what keeps worktrees busy, which a test can make one whose machine is not reached.
    let occupancy = OccupancySpy()
    private nonisolated(unsafe) var processes: [Int32] = []

    /// Flows in memory and the plugins this Mac's host makes of them in `<base>/support`.
    struct Flows {
        let store: any FlowStore
        let plugins: TestFlowPlugins
    }

    /// The app's flows; `nil` when the harness runs without them.
    let flows: Flows?

    /// Creates the repositories, each with one commit on `main`.
    ///
    /// - Parameters:
    ///   - repositories: Folder names; a name may hold `/` for a repository deeper down.
    ///   - hookServer: The app's hook server; a fake that never reports by default.
    ///   - serviceRunner: The runner of the app's services; the harness's own by default.
    ///   - fileWatcher: The app's file watcher; one that never reports by default, so tests refresh
    ///     themselves.
    ///   - sessions: Makes the app's session store from Claude Code's folder of the harness; one that
    ///     lists nothing by default.
    ///   - mover: Renames folders into the trash and back; `rename(2)` by default, a failing one stands
    ///     in for a trash on another volume.
    ///   - portProbe: Tells which ports are in use; the real sockets by default.
    ///   - portAllocator: The range and size of the workspaces' blocks of ports.
    ///   - flows: The app's flows, kept in memory; `nil` runs without.
    ///   - flowsOnDisk: Keeps the flows as files in `<base>/support/flows`, starting with the empty
    ///     `Default`, instead of `flows` in memory.
    ///   - hasInbox: Gives the app an Inbox over `<base>/support`.
    ///   - gitThroughHost: Reaches git through this Mac's in-process host, as the app does, rather than directly.
    ///   - hooks: Hands the hooks of a real hook server to this Mac's in-process host, which then keeps the projects'
    ///     preferences too, as the app's does: the host reads them for an agent's copy. `nil` for none.
    ///   - transport: Stands between the app and this Mac's host on each connection; `nil` leaves them together.
    ///   - turns: How long this Mac's host waits, and how often it checks, for the agents' turns; its wake grace is
    ///     the app's for the reports of workspaces too. Its clock is ``clock``.
    ///   - hostWatchesFolders: Whether this Mac's host watches the projects' lists of workspaces on disk and tells the
    ///     app of their changes; without, only what the test does refreshes the app, as with `fileWatcher`.
    ///   - hostPreferences: Keeps the projects' preferences on this Mac's host, as the app does, in place of
    ///     ``preferences``: the host then reads them, such as for `workspace_settings`.
    ///   - hostRunLog: Keeps the workspaces' last runs on this Mac's host, as the app does, in place of memory: the
    ///     host then reads them, such as for `workspace_settings`.
    /// - Throws: When a folder or a git command fails.
    init(
        repositories: [String] = ["repo"],
        hookServer: any HookServer = FakeHookServer(),
        serviceRunner: (any ProcessRunner)? = nil,
        fileWatcher: any FileWatcher = FakeWatcher(),
        sessions: (ClaudeFolders) -> any SessionStore = { _ in FakeSessions() },
        mover: @escaping WorktreeTrash.Mover = WorktreeTrash.rename,
        portProbe: any PortProbe = SocketPortProbe(),
        portAllocator: PortBlockAllocator = .standard,
        flows: [Flow]? = nil,
        flowsOnDisk: Bool = false,
        hasInbox: Bool = false,
        gitThroughHost: Bool = false,
        hooks: EngineHookRelay? = nil,
        transport: (@Sendable (any HostTransport) -> any HostTransport)? = nil,
        turns: AgentTurnTimings = AgentTurnTimings(),
        hostWatchesFolders: Bool = true,
        hostPreferences: Bool = false,
        hostRunLog: Bool = false
    ) async throws {
        let clock = TaskClock()
        self.clock = clock
        var turns = turns
        turns.now = { clock.date }
        self.turns = turns
        self.gitThroughHost = gitThroughHost
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        base = URL(filePath: PathKey.real(folder), directoryHint: .isDirectory)
        let support = AppSupportFolder(url: base.appending(path: "support", directoryHint: .isDirectory))
        automations = hasInbox ? try AutomationsFixture.services(base: base, support: support) : nil
        if flowsOnDisk {
            self.flows = Flows(
                store: FileFlowStore(folder: support, watcher: FakeWatcher()),
                plugins: TestFlowPlugins(in: support.url)
            )
        } else {
            self.flows = flows.map { Flows(store: FakeFlowStore($0), plugins: TestFlowPlugins(in: support.url)) }
        }
        client = CLIGitClient(runner: runner)
        claudeHome = ClaudeFolders(root: base.appending(path: "claude", directoryHint: .isDirectory))
        self.serviceRunner = serviceRunner ?? runner
        self.fileWatcher = fileWatcher
        let doubles = ClaudeDoubles(hookServer: hookServer, sessions: sessions(claudeHome))
        claude = doubles
        self.mover = mover
        self.portProbe = portProbe
        self.portAllocator = portAllocator
        removals = Self.removalSpy(
            trash: mover,
            ports: PortLedger(probe: portProbe, allocator: portAllocator),
            runner: self.serviceRunner,
            home: base
        )
        // What a test plays straight into the app reaches the host's turns of the agents too.
        let played = hooks ?? EngineHookRelay()
        self.played = played
        // The host follows the registry the app's sessions read.
        let registry: @Sendable () -> AsyncStream<[AgentPresence]> = { [sessions = doubles.sessions] in
            sessions.liveSessionUpdates()
        }
        let host: LocalHost =
            gitThroughHost
            ? .inProcess(
                processes: self.serviceRunner,
                hooks: played,
                turnTimings: turns,
                liveSessions: registry,
                watchesFolders: hostWatchesFolders,
                deleteParts: Self.deleteParts(removals, occupancy, leftBehind),
                flowCommands: self.serviceRunner,
                flowPlugins: self.flows?.plugins
            )
            : .inProcess(
                hooks: played,
                turnTimings: turns,
                liveSessions: registry,
                watchesFolders: hostWatchesFolders,
                deleteParts: Self.deleteParts(removals, occupancy, leftBehind),
                flowCommands: self.serviceRunner,
                flowPlugins: self.flows?.plugins
            )
        let thisMac =
            transport.map { wrap in
                LocalHost(hostId: host.hostId, build: host.build) { wrap(await host.connect()) }
            } ?? host
        app = AppStore(
            services: Self.services(
                base: base,
                runner: self.serviceRunner,
                claude: claude,
                settings: settings,
                appState: appState,
                preferences: hooks == nil && !hostPreferences
                    ? preferences : HostProjectPreferences(client: thisMac.client, delay: .zero),
                // This Mac's host keeps the backlogs: its agents' backlog tools change them there.
                backlog: HostBacklogStorage(client: thisMac.client, delay: .zero),
                workspaceRuns: hostRunLog
                    ? HostWorkspaceRunLog(client: thisMac.client, failed: { _, _ in }) : WorkspaceRunCache(send: nil),
                thisMac: gitThroughHost ? thisMac : nil
            )
            .watching(with: fileWatcher)
            .probing(with: files)
            .following(self.flows)
            .worktrees(removals)
            .locating(with: locator)
            .stopping(with: leftBehind)
            .occupying(with: occupancy)
            .automating(with: automations),
            thisMac: thisMac,
            commandShortcut: { _, _ in nil }
        )
        // The app connects this Mac's host first thing at its start: a test that never starts it reaches the host's
        // keeper of the trash too.
        app.machines.start()
        center = Self.reviewCenter(details: client, app: app)
        center.delegate = terminals
        app.reviews = center
        Self.follow(app, played, clock: clock, turns: turns)
        for name in repositories {
            let repo = base.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try await git("init", "--quiet", "--initial-branch=main", in: repo)
            try write("shared.txt", "one\n", in: repo)
            try await commitAll("initial", in: repo)
        }
    }

    deinit {
        for hooks in relaunched + [played] { hooks.stopEngine() }
        for pid in processes { kill(pid, SIGTERM) }
        try? FileManager.default.removeItem(at: base)
    }

    // swiftlint:disable:next function_parameter_count
    private static func services(
        base: URL,
        runner: any ProcessRunner,
        claude: ClaudeDoubles,
        settings: FakeSettings,
        appState: FakeAppState,
        preferences: any ProjectPreferencesStorage,
        backlog: any BacklogStorage,
        workspaceRuns: any WorkspaceRunRecording,
        thisMac: LocalHost?
    ) -> StoreServices {
        let client: any GitClient = thisMac.map { HostGitClient(client: $0.client) } ?? CLIGitClient(runner: runner)
        let claudeHome = ClaudeFolders(root: base.appending(path: "claude", directoryHint: .isDirectory))
        return StoreServices(
            git: MachineGit(git: client, workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent, git: client)),
            worktrees: GitWorktreeManager(
                git: client,
                workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                runner: runner,
                shell: "/bin/sh",
                home: base
            ),
            adapters: AgentAdapterSet([
                ClaudeAdapter(
                    locator: FakeLocator(),
                    writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/hooks.json")) }
                )
            ]),
            hookServer: claude.hookServer,
            sessions: claude.sessions,
            settings: settings,
            appState: appState,
            notifier: FakeNotifier(),
            fileWatcher: FakeWatcher(),
            folderWatcher: FakeWatcher(),
            files: DiskFileProbe(),
            agentFiles: AgentFilesSync.onThisMac,
            environment: [:],
            // Through the host, the list is the host's, which tells when a workspace comes or goes past the app.
            inventory: thisMac.map { HostWorktrees(client: $0.client) as any WorktreeInventory }
                ?? DiskWorktreeInventory.onThisMac(git: client, claude: claudeHome, home: base),
            occupancy: MachineProcesses.onThisMac(claude: claudeHome),
            backlog: backlog,
            preferences: preferences,
            commandLines: DarwinProcessTable(),
            leftBehind: MachineProcesses.onThisMac(claude: claudeHome),
            workspaceRuns: workspaceRuns,
            supportFolder: base.appending(path: "support", directoryHint: .isDirectory),
            createFolder: { try FolderMaker().make(at: $0) }
        )
    }

    /// The real worktree manager, whose trash renames folders with `mover` and whose blocks of ports
    /// come from `ports`, behind a spy.
    private static func removalSpy(
        trash mover: @escaping WorktreeTrash.Mover,
        ports: PortLedger,
        runner: any ProcessRunner,
        home: URL
    ) -> RemovalSpy {
        let disk = DiskWorkspaceMaker(
            platform: DarwinPlatform(processes: runner, shell: "/bin/sh"),
            agents: AgentDefinitions.known.registry,
            ports: ports,
            trash: WorktreeTrash(move: mover)
        )
        return RemovalSpy(
            GitWorktreeManager(
                git: CLIGitClient(runner: runner),
                workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                maker: disk,
                scripts: disk,
                remover: disk,
                home: home
            ),
            remover: disk
        )
    }

    /// What this Mac's host's own Deletes run on: the app's spies, so they remove, purge and stop processes as the
    /// app's own removals do.
    ///
    /// Their wait for the window to retire the tabs never lapses: the window's answer, or its leaving, ends it however
    /// long a loaded machine takes.
    private static func deleteParts(
        _ removals: RemovalSpy,
        _ occupancy: OccupancySpy,
        _ leftBehind: LeftBehindSpy
    ) -> DeleteParts {
        DeleteParts(remover: removals, occupancy: occupancy, leftBehind: leftBehind, afterRetireWait: { _, _ in })
    }

    private static func reviewCenter(details: any GitDetails, app: AppStore) -> ReviewCenter {
        ReviewCenter(
            services: ReviewServices(
                trash: { _, _ in },
                readFile: { _, _ in nil },
                fileSize: { _, _ in nil },
                rollBackBlocks: { _ in .changedOnDisk },
                details: details
            ),
            app: app
        )
    }

    /// Quits the current app store and starts a new one on what it saved, as a relaunch does.
    func relaunch(quitting: Bool = true) async {
        // Its own save at quit lands after any write still under way, as in the app.
        if quitting { await app.shutdown() }
        // A store the test never started saves nothing; the next one reads its state all the same.
        appState.saved.withLock { $0 = app.stateKeeper.snapshot() }
        // A new run's ledger remembers nothing: only the markers say which blocks are held.
        removals = Self.removalSpy(
            trash: mover,
            ports: PortLedger(probe: portProbe, allocator: portAllocator),
            runner: serviceRunner,
            home: base
        )
        relaunched.append(played)
        let played = EngineHookRelay()
        self.played = played
        let registry: @Sendable () -> AsyncStream<[AgentPresence]> = { [sessions = claude.sessions] in
            sessions.liveSessionUpdates()
        }
        let thisMac: LocalHost =
            gitThroughHost
            ? .inProcess(
                processes: serviceRunner,
                hooks: played,
                turnTimings: turns,
                liveSessions: registry,
                deleteParts: Self.deleteParts(removals, occupancy, leftBehind),
                flowCommands: self.serviceRunner,
                flowPlugins: self.flows?.plugins
            )
            : .inProcess(
                hooks: played,
                turnTimings: turns,
                liveSessions: registry,
                deleteParts: Self.deleteParts(removals, occupancy, leftBehind),
                flowCommands: self.serviceRunner,
                flowPlugins: self.flows?.plugins
            )
        app = AppStore(
            services: Self.services(
                base: base,
                runner: serviceRunner,
                claude: claude,
                settings: settings,
                appState: appState,
                preferences: preferences,
                backlog: HostBacklogStorage(client: thisMac.client, delay: .zero),
                workspaceRuns: WorkspaceRunCache(send: nil),
                thisMac: gitThroughHost ? thisMac : nil
            )
            .watching(with: fileWatcher)
            .probing(with: files)
            .following(flows)
            .worktrees(removals)
            .locating(with: locator)
            .stopping(with: leftBehind)
            .occupying(with: occupancy)
            .automating(with: automations),
            thisMac: thisMac,
            commandShortcut: { _, _ in nil }
        )
        center = Self.reviewCenter(details: client, app: app)
        center.delegate = terminals
        app.reviews = center
        Self.follow(app, played, clock: clock, turns: turns)
        await app.start(launchDirectory: nil)
    }

    /// Has `app` play what it is played into `played` too, go by `clock` and the wake grace of `turns`, and keep
    /// its notices until a test dismisses or expires them.
    private static func follow(_ app: AppStore, _ played: EngineHookRelay, clock: TaskClock, turns: AgentTurnTimings) {
        app.playHooks(into: played)
        app.now = { clock.date }
        // Under load a test outlasts the seconds a notice stands on its own, and finds it gone to the history.
        app.noticeCenter.clock = NoticeClock(
            now: { ContinuousClock.now },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    // MARK: - Folders

    func repo(_ name: String = "repo") -> URL {
        base.appending(path: name, directoryHint: .isDirectory)
    }

    var workspacesRoot: URL {
        base.appending(path: ".drakkar/worktrees", directoryHint: .isDirectory)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    func write(_ path: String, _ text: String, in folder: URL) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    // MARK: - Git

    @discardableResult
    func git(_ arguments: String..., in folder: URL) async throws -> String {
        try await git(arguments, in: folder)
    }

    @discardableResult
    func git(_ arguments: [String], in folder: URL) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder)
        )
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments.joined(separator: " "),
                status: result.status,
                message: result.stderrText
            )
        }
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func commitAll(_ message: String, in folder: URL) async throws -> String {
        try await git("add", "--all", in: folder)
        try await git("commit", "--quiet", "-m", message, in: folder)
        return try await git("rev-parse", "HEAD", in: folder)
    }

    /// The paths `git worktree list` prints, the main checkout first.
    func listedWorktrees(in repo: URL) async throws -> [String] {
        try await git("worktree", "list", "--porcelain", in: repo)
            .split(separator: "\n")
            .filter { $0.hasPrefix("worktree ") }
            .map { String($0.dropFirst("worktree ".count)) }
    }

    /// The gitdir entries under `.git/worktrees`.
    func gitdirEntries(in repo: URL) -> [String] {
        let folder = repo.appending(path: ".git/worktrees")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
            .sorted()
    }

    // MARK: - Claude copies

    /// Adds a Claude subagent's copy the way Claude Code does: `<main>/.claude/worktrees/<name>` on
    /// `worktree-<name>` from `base`, with `CLAUDE_BASE` in its gitdir.
    @discardableResult
    func addClaudeCopy(_ name: String, base: String, in repo: URL) async throws -> URL {
        let copy = repo.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
        try await git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "worktree-\(name)",
            copy.path(percentEncoded: false),
            base,
            in: repo
        )
        let gitdir = try await git("rev-parse", "--git-dir", in: copy)
        try Data(base.utf8).write(to: URL(filePath: gitdir).appending(path: "CLAUDE_BASE"))
        return copy
    }

    /// Locks a copy as Claude Code does for the process `pid` started at `start`.
    func lockAsClaude(_ copy: URL, pid: Int32, start: String, in repo: URL) async throws {
        let reason = "claude agent \(copy.lastPathComponent) (pid \(pid) start \(start))"
        try await git("worktree", "lock", "--reason", reason, copy.path(percentEncoded: false), in: repo)
    }

    /// Leaves `sessions/<pid>.json` as a running Claude Code does.
    func writeSession(pid: Int32, cwd: URL, start: String) throws {
        try FileManager.default.createDirectory(at: claudeHome.sessions, withIntermediateDirectories: true)
        let json =
            #"{"pid":\#(pid),"sessionId":"s","cwd":"\#(cwd.path(percentEncoded: false))","procStart":"\#(start)"}"#
        try Data(json.utf8).write(to: claudeHome.sessions.appending(path: "\(pid).json"))
    }

    // MARK: - Processes

    /// Starts `sleep` with its working directory in `folder`, outside this process's tree, as a server
    /// started in another terminal or a claude run elsewhere would be; it is stopped by its pid when the
    /// test ends.
    func startProcess(in folder: URL) async throws -> Int32 {
        let pid = try await Self.startOutside(in: folder)
        processes.append(pid)
        return pid
    }

    /// Starts `sleep` as `startProcess(in:)` does, under another name: `name` is its `argv[0]`, the
    /// command a program such as `node` is started as.
    func startProcess(in folder: URL, named name: String) async throws -> Int32 {
        let pid = try await Self.startOutside(in: folder, named: name)
        processes.append(pid)
        try await Self.waitUntilStarted(pid, as: name)
        return pid
    }

    /// Starts `sleep 300` in `folder` from a shell that exits at once, so launchd becomes its parent.
    static func startOutside(in folder: URL, named name: String? = nil) async throws -> Int32 {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = [
            "-c", #"cd "$1" || exit 1; (exec -a "$2" /bin/sleep 300 </dev/null >/dev/null 2>&1) & echo $!"#, "sh",
            folder.path(percentEncoded: false), name ?? "/bin/sleep",
        ]
        shell.standardOutput = Pipe()
        let text = String(bytes: try await runToEnd(shell), encoding: .utf8) ?? ""
        guard let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CocoaError(.executableLoad)
        }
        return pid
    }

    /// Starts Claude Code as installed in `folder`, as this process's child as a tab's claude is
    /// Drakkar's: its version file `2.1.310`, through a `claude` link, as a login shell runs it.
    ///
    /// - Returns: The process, stopped when the test ends.
    func startInstalledClaude(in folder: URL) async throws -> Process {
        let install = base.appending(path: "claude-install", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let version = install.appending(path: "2.1.310", directoryHint: .notDirectory)
        let link = install.appending(path: "claude", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: version.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: version)
            // A copied system binary is killed at launch until it is signed again.
            let signed = try await runner.run(
                ProcessRequest(
                    executable: "/usr/bin/codesign",
                    arguments: ["--force", "-s", "-", version.path(percentEncoded: false)]
                )
            )
            guard signed.succeeded else { throw CocoaError(.executableLoad) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: version)
        }
        let argv0 = "-" + link.path(percentEncoded: false)
        let claude = Process()
        claude.executableURL = URL(filePath: "/bin/sh")
        claude.arguments = [
            "-c", #"cd "$1" || exit 1; exec -a "$2" "$3" 300"#, "sh",
            folder.path(percentEncoded: false), argv0, link.path(percentEncoded: false),
        ]
        try claude.run()
        processes.append(claude.processIdentifier)
        try await Self.waitUntilStarted(claude.processIdentifier, as: argv0)
        return claude
    }

    /// Starts what an agent's background command leaves once its shell ends: from a shell in `folder` that
    /// exits at once, with `token` as `DRAKKAR_TOKEN`, so launchd becomes its parent.
    ///
    /// One name is one process; two are a pipeline in a process group of its own, as `tail -f log | grep
    /// FAIL &`: the first `/bin/sleep`, whose environment macOS hides as of any Apple program such as
    /// `tail`, the second as Claude Code's `ugrep`, a program of its own whose environment reads. Those
    /// read run a copy of `sleep` signed again, started as their name.
    ///
    /// - Parameters:
    ///   - folder: The working directory.
    ///   - names: One or two names.
    ///   - token: `DRAKKAR_TOKEN`; `nil` leaves it out.
    /// - Returns: The pids, in the order of `names`.
    /// - Throws: When the copy of `sleep` or the processes cannot be made.
    func startLeftBehind(in folder: URL, _ names: [String], token: String?) async throws -> [Int32] {
        precondition((1...2).contains(names.count), "one process or a pipeline of two")
        let copy = try await signedSleep()
        let commands = names.enumerated().map { index, name in
            index == 0 && names.count > 1
                ? "/bin/sleep 300 </dev/null"
                : #"(exec -a "\#(name)" "$2" 301 </dev/null >/dev/null 2>&1)"#
        }
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        // Job control gives the pipeline a group of its own: `jobs -p` is its first process, `$!` its last.
        shell.arguments = [
            "-c", #"cd "$1" || exit 1; set -m; "# + commands.joined(separator: " | ") + #" & echo $(jobs -p) $!"#,
            "sh", folder.path(percentEncoded: false), copy.path(percentEncoded: false),
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[DrakkarEnvironment.token] = token
        shell.environment = environment
        shell.standardOutput = Pipe()
        let text = String(bytes: try await runToEnd(shell), encoding: .utf8) ?? ""
        let printed = text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        // A single command is printed twice, as the group's first and last.
        var pids: [Int32] = []
        for pid in printed where !pids.contains(pid) { pids.append(pid) }
        guard pids.count == names.count else { throw CocoaError(.executableLoad) }
        processes += pids
        for (pid, name) in zip(pids, names) where pid != pids.first || names.count == 1 {
            try await Self.waitUntilStarted(pid, as: name)
        }
        return pids
    }

    /// A copy of `/bin/sleep` signed again, made once: macOS reads the environment of no Apple program.
    private func signedSleep() async throws -> URL {
        let folder = base.appending(path: "left-behind", directoryHint: .isDirectory)
        let copy = folder.appending(path: "sleep", directoryHint: .notDirectory)
        guard !FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)) else { return copy }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: copy)
        // A copied system binary is killed at launch until it is signed again.
        let signed = try await runner.run(
            ProcessRequest(
                executable: "/usr/bin/codesign",
                arguments: ["--force", "-s", "-", copy.path(percentEncoded: false)]
            )
        )
        guard signed.succeeded else { throw CocoaError(.executableLoad) }
        return copy
    }

    /// True while the process `pid` runs.
    static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Waits until `pid` runs as `argv0`: the shell that starts it execs it a moment later.
    private static func waitUntilStarted(_ pid: Int32, as argv0: String) async throws {
        guard await eventually({ DarwinProcessTable().arguments(of: pid)?.first == argv0 }) else {
            throw CocoaError(.executableLoad)
        }
    }

    /// Stops a process this harness started and waits until it is gone.
    func stopProcess(_ pid: Int32) {
        guard processes.contains(pid) else { return }
        kill(pid, SIGTERM)
        // launchd reaps it; the tests read "gone" right after.
        for _ in 0..<200 where kill(pid, 0) == 0 { usleep(10_000) }
    }

    /// The start time `ps` gives, as Claude Code writes it into its lock: C locale, UTC.
    func startTime(of pid: Int32) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(
                executable: "/bin/ps",
                arguments: ["-o", "lstart=", "-p", String(pid)],
                environment: ["LC_ALL": "C", "TZ": "UTC"]
            )
        )
        return result.stdoutText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Projects

    /// Opens a project and reads its worktrees.
    func open(_ folder: URL) async -> ProjectStore {
        let project = await app.opened(folder)
        await project.refreshGit()
        // This Mac's host lists the repositories as the app's lists them, through it or not: it counts their workspaces
        // that hold their agents.
        if let engine = played.engine.withLock({ $0 }) {
            for store in [project] + project.members {
                guard let layout = store.watch.worktreeLayout else { continue }
                await engine.layOut(store.project.root, as: layout)
            }
        }
        return project
    }

    /// Creates a workspace from `project` with a shell tab and returns it.
    func newWorkspace(
        in project: ProjectStore,
        type: String? = nil,
        name: String? = nil,
        base: String? = nil
    ) async throws -> WorkspaceModel {
        let before = Set(project.workspaces.map(\.path))
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: type, branchName: name, base: base, agent: .shell)
        )
        if let error = project.creations.error {
            Issue.record("workspace not created: \(error.explanation) \(error.gitMessage ?? "")")
        }
        await project.refreshGit()
        return try #require(project.workspaces.first { !before.contains($0.path) })
    }
}

extension AppStore {
    /// Opens `folder` as ``open(_:in:focus:)`` does, for a test whose project no purge holds: one that does not open
    /// fails the test, and a store that never opened stands in, so the test goes on to its own checks.
    func opened(_ folder: URL, in window: WindowModel? = nil, focus: Bool = true) async -> ProjectStore {
        if let project = await open(folder, in: window, focus: focus) { return project }
        Issue.record("\(folder.path(percentEncoded: false)) did not open")
        return ProjectStore(project: Project(root: folder), services: services, app: self)
    }
}

/// What the app hears from Claude Code: hook events and session files.
private struct ClaudeDoubles {
    let hookServer: any HookServer
    let sessions: any SessionStore
}

extension StoreServices {
    /// The services with `files` in place of theirs.
    fileprivate func probing(with files: any FileProbe) -> StoreServices {
        var services = self
        services.files = files
        return services
    }

    /// The services with `watcher` in place of theirs.
    fileprivate func watching(with watcher: any FileWatcher) -> StoreServices {
        var services = self
        services.fileWatcher = watcher
        services.folderWatcher = watcher
        return services
    }

    /// The services with flows and their plugins; `nil` keeps them off.
    fileprivate func following(_ flows: DiskWorkspaces.Flows?) -> StoreServices {
        var services = self
        services.flowStore = flows?.store
        services.flowPlugins = flows?.plugins
        return services
    }

    /// The services with `automations` in place of theirs.
    fileprivate func automating(with automations: AutomationServices?) -> StoreServices {
        var services = self
        services.automations = automations
        return services
    }

    /// The services with `worktrees` in place of theirs.
    fileprivate func worktrees(_ worktrees: any WorktreeManager) -> StoreServices {
        var services = self
        services.worktrees = worktrees
        return services
    }

    /// The services with `locator` in place of theirs.
    fileprivate func locating(with locator: any AgentLocator) -> StoreServices {
        var services = self
        services.adapters = AgentAdapterSet([
            ClaudeAdapter(
                locator: locator,
                writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/hooks.json")) }
            )
        ])
        return services
    }

    /// The services with `occupancy` asked first.
    fileprivate func occupying(with occupancy: OccupancySpy) -> StoreServices {
        var services = self
        occupancy.inner.withLock { $0 = services.occupancy }
        services.occupancy = occupancy
        return services
    }

    /// The services with `leftBehind` in place of theirs.
    fileprivate func stopping(with leftBehind: any LeftBehindProcesses) -> StoreServices {
        var services = self
        services.leftBehind = leftBehind
        return services
    }
}

extension ReviewStore {
    /// The open Delete dialog's facts.
    func deleteDialog() throws -> DeleteFacts {
        guard case .delete(let facts) = dialog else {
            throw CancellationError()
        }
        return facts
    }
}

extension ProjectStore {
    /// `text` without the folders of the project's checkouts: they keep their `ws-N` names, which are no
    /// names the tools give.
    func withoutFolders(_ text: String) -> String {
        ([main] + workspaces).reduce(text) { text, workspace in
            text.replacingOccurrences(of: WorkspaceEnvironment.path(of: workspace.path), with: "")
        }
    }
}
