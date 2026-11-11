import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What starting the agent of a workspace one of the engine's agents created needs, once its setup lets it.
final class ChildStart: Sendable, Codable {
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
    /// The pane of the agent that created it.
    let requester: String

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
        requester: String
    ) {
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
    }
}

/// A child whose setup waits for the user's "Run this setup?", with what starts its agent after the answer.
struct WaitingChild: Sendable, Codable {
    var wait: HostSetupWait
    var start: ChildStart
}

/// The workspaces the engine's agents create and the agents the engine starts in them (`HostEngine+WorkspaceCreate`).
///
/// A server keeps the agents started and the setups waiting in `agent-starts.json` of its data folder, 0600:
/// `{"version": 1, "started": [HostStartedAgent], "waiting": [{"wait": HostSetupWait, "start": ChildStart}]}`, so a
/// Mac that connects after the daemon restarted still shows each agent and asks about each setup, and the answer still
/// starts the agent. This Mac's host keeps them in memory: its window starts its agents' children itself.
struct EngineChildStarts {
    static let fileName = "agent-starts.json"
    /// Version of the file's layout.
    static let currentVersion = 1

    /// The agents the engine started, by pane, until a client closes the pane.
    var started: [String: HostStartedAgent] = [:] {
        didSet { save() }
    }
    /// The children whose setup waits for the user, by the normalized path of the workspace.
    var waiting: [String: WaitingChild] = [:] {
        didSet { save() }
    }
    /// The lowercased tools' names and the branches of the children being created, each after the normalized root of
    /// its project and a newline.
    var reserved: Set<String> = []

    private var files: StateFiles

    private struct File: Codable {
        var version = EngineChildStarts.currentVersion
        var started: [HostStartedAgent]
        var waiting: [WaitingChild]
    }

    /// Reads what `folder` keeps, leaving out the agents and setups whose workspace is gone; `nil` keeps them in memory.
    init(folder: URL?, log: any HostLog) {
        files = StateFiles(folder: folder, version: Self.currentVersion, log: log)
        guard let file = files.read(File.self, from: Self.fileName) else { return }
        let isThere = { (folder: String) in FileManager.default.fileExists(atPath: folder) }
        let started = file.started.filter { isThere($0.workspace.folder) }
        let waiting = file.waiting.filter { isThere($0.wait.workspace) }
        // The observers do not run in the initializer.
        self.started = Dictionary(started.map { ($0.agentID, $0) }) { _, last in last }
        self.waiting = Dictionary(waiting.map { (PathKey.normalized(URL(filePath: $0.wait.workspace)), $0) }) { _, last in
            last
        }
        if started.count < file.started.count || waiting.count < file.waiting.count { save() }
    }

    private func save() {
        files.write(
            File(
                started: started.values.sorted { $0.agentID < $1.agentID },
                waiting: waiting.values.sorted { $0.wait.workspace < $1.wait.workspace }
            ),
            to: Self.fileName
        )
    }
}
