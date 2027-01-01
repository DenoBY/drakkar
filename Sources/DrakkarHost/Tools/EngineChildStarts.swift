import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What starting the agent of a workspace one of the engine's agents created needs, once its setup lets it.
struct ChildStart: Sendable, Codable {
    /// The root of the project's main checkout.
    let project: URL
    /// The project's name, as the client that placed the creator named it.
    let projectName: String
    let layout: WorktreeLayout
    /// The workspace made.
    let workspace: Workspace
    /// Its name in the tools, the tab's title.
    let name: String
    let ports: PortBlock?
    /// The id of its marker.
    let markerID: UUID?
    /// The agent's first prompt.
    let task: String
    let agent: AgentKind
    let requester: String?
    let model: String?
    /// The projects of a workspace of several repositories, whose setups run before its agent starts; `nil` for a
    /// workspace of one.
    let group: ChildGroup?
    /// The paired device that last set it going: once that is removed, its agent waits for the user.
    var device: HostEngine.DeviceID?

    init(
        project: URL,
        projectName: String,
        layout: WorktreeLayout,
        workspace: Workspace,
        name: String,
        ports: PortBlock?,
        markerID: UUID?,
        task: String,
        agent: AgentKind,
        requester: String?,
        model: String? = nil,
        group: ChildGroup? = nil,
        device: HostEngine.DeviceID?
    ) {
        self.group = group
        self.device = device
        self.project = project
        self.projectName = projectName
        self.layout = layout
        self.workspace = workspace
        self.name = name
        self.ports = ports
        self.markerID = markerID
        self.task = task
        self.agent = agent
        self.requester = requester
        self.model = model
    }

    var workspaceID: UUID? { group?.id ?? markerID }
}

/// The projects of a workspace of several repositories one of the engine's agents created.
struct ChildGroup: Sendable, Codable, Hashable {
    /// A project with a worktree in it.
    struct Member: Sendable, Codable, Hashable {
        /// The project's name, its folder's name.
        var name: String
        /// The root of the project's main checkout.
        var project: URL
        var worktree: URL
    }

    /// The id of the workspace's record.
    var id: UUID
    /// Its projects whose setups run, in the folder's order.
    ///
    /// The folder's own root is left out: its setup is its window's.
    var members: [Member]
    /// `$DRAKKAR_PROJECTS`: every project it holds, in the folder's order.
    var projects: [String]
    var leftOut: [URL]?
}

/// What makes two `create_workspaces` calls the same: the agent that asks, from the same workspace, the same tasks.
struct CreationCallKey: Hashable {
    let agentID: String
    /// The normalized path of the caller's workspace.
    let parent: String
    let tasks: [WorkspaceTaskArguments]
}

/// What a `create_workspaces` call came to: its answer, and the objects of its tasks when it went as far as making them.
struct CreationMade: Sendable {
    var answer: AgentToolAnswer
    /// One object per task, `nil` for a call refused before any was made.
    var entries: [JSONValue]?
    /// The line on the uncommitted changes the new workspaces leave behind.
    var leftBehind: String?
    /// The normalized folders of the children whose setup was to wait for "Run this setup?".
    var waits: Set<String> = []
}

/// One `create_workspaces` call, which a repeat of it joins.
final class CreationCall: Sendable {
    let made: Task<CreationMade, Never>
    /// The client whose window makes the children, `nil` for the engine's own.
    let origin: String?
    /// The apply the window makes them under.
    let apply: UUID?
    let failures = ChildFailures()
    private let answeredTime = Mutex<ContinuousClock.Instant?>(nil)

    init(made: Task<CreationMade, Never>, origin: String? = nil, apply: UUID? = nil) {
        self.made = made
        self.origin = origin
        self.apply = apply
    }

    /// When it was answered, `nil` while it runs.
    var answeredAt: ContinuousClock.Instant? { answeredTime.withLock { $0 } }

    func answered(at instant: ContinuousClock.Instant = .now) {
        answeredTime.withLock { $0 = instant }
    }
}

/// The children of this Mac's window's `create_workspaces` call whose creation failed after the window reported them
/// added, by normalized folder, with why: the same call again answers that, not `removed`.
final class ChildFailures: Sendable {
    private let reasons = Mutex<[String: String]>([:])

    func note(_ reason: String, at folder: String) {
        reasons.withLock { $0[folder] = reason }
    }

    func reason(at folder: String) -> String? {
        reasons.withLock { $0[folder] }
    }
}

/// A child whose setup waits for the user's "Run this setup?", with what starts its agent after the answer.
struct WaitingChild: Sendable, Codable {
    var wait: HostSetupWait
    var start: ChildStart
}

/// The workspaces the engine's agents create and the agents the engine starts in them (`WorkspaceCreations`).
///
/// A server keeps the agents started and the setups waiting in `agent-starts.json` of its data folder, 0600:
/// `{"version": 1, "started": [HostStartedAgent], "waiting": [{"wait": HostSetupWait, "start": ChildStart}], "setups":
/// [{"start": ChildStart, "setup": WorkspaceSetup}]}`, so a Mac that connects after the daemon restarted still shows each
/// agent and asks about each setup, and the answer still starts the agent; an agent whose setup failed or was cut short
/// keeps its task. This Mac's host keeps them in memory: its window starts its agents' children itself.
struct EngineChildStarts {
    static let fileName = "agent-starts.json"

    /// The agents the engine started, by pane, until a client closes the pane.
    var started: [String: HostStartedAgent] = [:] {
        didSet { save() }
    }
    /// The children whose setup waits for the user, by the normalized path of the workspace.
    var waiting: [String: WaitingChild] = [:] {
        didSet { save() }
    }
    /// The children made since the engine started, by the normalized path of the workspace, and those of before whose
    /// agent still waits.
    var setups: [String: ChildSetup] = [:] {
        didSet { save() }
    }
    /// The lowercased tools' names and the branches of the children being created, each after the normalized root of
    /// its project and a newline.
    var reserved: Set<String> = []
    /// The folders of the children made, by their tools' names lowercased after the normalized root of their project and
    /// a newline, while the project's list may not show them yet.
    var made: [String: String] = [:]
    /// The `create_workspaces` calls running, or answered within ``retryWindow``, which a repeat of the same call gets.
    var calls: [CreationCallKey: CreationCall] = [:]
    /// The projects being added to workspaces of several repositories, each the normalized folder of the workspace,
    /// a newline and the normalized root of the project.
    var adding: Set<String> = []

    /// The lowercased tools' names and the branches of the children being created, or made while the list may not
    /// show them yet, in the project at the normalized `root`.
    func holding(in root: String) -> Set<String> {
        let prefix = root + "\n"
        return Set(reserved.union(made.keys).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    /// How long an answered call is kept, so the same call repeated gets its workspaces back.
    static let retryWindow = Duration.seconds(600)

    /// Drops the engine's own calls answered longer than ``retryWindow`` ago; a window's call is kept while its
    /// children are made, which only the window's rows tell (``WorkspaceCreations/forgetOldWindowCalls(rows:on:)``).
    mutating func forgetOldCalls() {
        let now = ContinuousClock.now
        calls = calls.filter { _, call in
            call.origin != nil || call.answeredAt.map { now - $0 < Self.retryWindow } ?? true
        }
    }

    private var files: StateFiles

    struct File: StateFileContent {
        var started: [HostStartedAgent]
        var waiting: [WaitingChild]
        var setups: [ChildSetup]?

        enum Versions: Int, DataFileVersions {
            case v1 = 1

            static let kind = DataFileKind.userData

            func upgraded(_ file: JSONValue) -> JSONValue? {
                switch self {
                case .v1: nil
                }
            }
        }
    }

    /// Reads what `folder` keeps, leaving out the agents and setups whose workspace is gone; `nil` keeps them in memory.
    init(folder: URL?, log: DrakkarLog) {
        files = StateFiles(folder: folder, log: log)
        guard let file = files.read(File.self, from: Self.fileName) else { return }
        let isThere = { (folder: String) in FileManager.default.fileExists(atPath: folder) }
        let started = file.started.filter { isThere($0.workspace.folder) }
        let waiting = file.waiting.filter { isThere($0.wait.workspace) }
        // The observers do not run in the initializer.
        self.started = Dictionary(started.map { ($0.agentID, $0) }) { _, last in last }
        let byFolder = waiting.map { (PathKey.normalized($0.wait.workspace), $0) }
        self.waiting = Dictionary(byFolder) { _, last in last }
        let asked = Dictionary(
            waiting.map { child in
                let setup = ChildSetup(start: child.start, setup: WorkspaceSetup(.waitsForApproval, agent: .comes))
                return (setup.key, setup)
            }
        ) { first, _ in first }
        let begun = Set(started.map { PathKey.normalized($0.workspace.folder) })
        let kept = (file.setups ?? []).filter { child in
            isThere(child.start.workspace.path.path(percentEncoded: false)) && !begun.contains(child.key)
        }
        self.setups = asked.merging(kept.map { ($0.key, $0.afterRestart(isWaiting: asked[$0.key] != nil)) }) { $1 }
        if started.count < file.started.count || waiting.count < file.waiting.count { save() }
    }

    /// What `folder` keeps, with the agents started before the engine restarted placed again in `places`: their tools
    /// find their workspace.
    static func kept(in folder: URL?, placing places: AgentPlaces, log: DrakkarLog) -> Self {
        let starts = Self(folder: folder, log: log)
        for started in starts.started.values {
            places.place(AgentPlacement(agentID: started.agentID, workspace: started.workspace))
        }
        return starts
    }

    private func save() {
        let awaited = setups.values.filter { $0.setup.agent != nil }
        files.write(
            File(
                started: started.values.sorted { $0.agentID < $1.agentID },
                waiting: waiting.values.sorted { $0.wait.workspace < $1.wait.workspace },
                setups: awaited.isEmpty ? nil : awaited.sorted { $0.key < $1.key }
            ),
            to: Self.fileName
        )
    }
}

/// The answer of a child of several repositories whose worktrees are added, told once the engine keeps its record: the
/// agent's next call finds it.
final class ListedAnswer: Sendable {
    private let told = Mutex<Task<Void, Never>?>(nil)

    /// Runs `listing`, then `answer`; once.
    func tell(after listing: @escaping @Sendable () async -> Void, then answer: @escaping @Sendable () -> Void) {
        told.withLock { told in
            guard told == nil else { return }
            told = Task {
                await listing()
                answer()
            }
        }
    }

    /// True once ``tell(after:then:)`` was called.
    var isTold: Bool { told.withLock { $0 != nil } }

    /// Waits until the answer is told, when it is under way.
    func wait() async {
        await told.withLock { $0 }?.value
    }
}
