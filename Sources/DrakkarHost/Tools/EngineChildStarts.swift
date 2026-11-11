import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What starting the agent of a workspace one of the engine's agents created needs, once its setup lets it.
final class ChildStart: Sendable {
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
struct WaitingChild: Sendable {
    let wait: HostSetupWait
    let start: ChildStart
}

/// The workspaces the engine's agents create and the agents the engine starts in them (`HostEngine+WorkspaceCreate`).
struct EngineChildStarts {
    /// The agents the engine started, by pane, until a client closes the pane.
    var started: [String: HostStartedAgent] = [:]
    /// The children whose setup waits for the user, by the normalized path of the workspace.
    var waiting: [String: WaitingChild] = [:]
    /// The lowercased tools' names of the children being created, by the normalized root of their project.
    var names: [String: Set<String>] = [:]
    /// The branches of the children being created, by the normalized root of their project.
    var branches: [String: Set<String>] = [:]

}
