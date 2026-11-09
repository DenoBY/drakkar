import DrakkarModel
import DrakkarProtocol
import Foundation
import os

/// Keeps this Mac's host told where the agent of each pane works: the host's registry answers which workspace an
/// agent's hooks and tools come from, so the window never works that out for it.
///
/// An agent's start carries its pane's placement itself; ``update(_:)`` places the rest, such as a shell pane whose
/// claude the shim starts, moves a pane that went to another workspace's tab and forgets one that closed. The calls
/// go out one by one in the order they were made: a forget never overtakes the place before it.
final class AgentPlacements {
    private enum Call {
        case place(AgentPlacement)
        case forget(String)
        case turn(AgentTurnParams)
    }

    /// The panes the host was told of, by agent id, with their workspaces.
    private var told: [String: AgentWorkspace?] = [:]
    private let calls: AsyncStream<Call>.Continuation
    private var sender: Task<Void, Never>?

    private static let log = Logger(subsystem: "dev.drakkar", category: "agents")

    init(client: HostClient) {
        let (stream, calls) = AsyncStream.makeStream(of: Call.self)
        self.calls = calls
        sender = Task { [weak self] in
            for await call in stream {
                do {
                    switch call {
                    case .place(let placement): _ = try await client.call(.agentPlace, placement)
                    case .forget(let agentID):
                        _ = try await client.call(.agentForget, AgentForgetParams(agentID: agentID))
                    case .turn(let told): _ = try await client.call(.agentTurn, told)
                    }
                } catch {
                    Self.log.error("The host did not take a pane's placement: \(String(describing: error))")
                    // Told again with the next update.
                    if case .place(let placement) = call { self?.told[placement.agentID] = nil }
                }
            }
        }
    }

    isolated deinit {
        calls.finish()
        sender?.cancel()
    }

    /// Tells the host of the panes in `placements` whose workspace it does not know yet, and forgets the panes it
    /// was told of that are no longer among them.
    func update(_ placements: [AgentPlacement]) {
        var current: [String: AgentWorkspace?] = [:]
        for placement in placements { current[placement.agentID] = .some(placement.workspace) }
        for (agentID, workspace) in current where told[agentID] != .some(workspace) {
            calls.yield(.place(AgentPlacement(agentID: agentID, workspace: workspace)))
        }
        for agentID in told.keys where current[agentID] == nil {
            calls.yield(.forget(agentID))
        }
        told = current
    }

    /// Tells the host a fact about the turn of the agent in the pane `agentID` that only the window knows, such as
    /// the exit of its process, in order with the panes' placements.
    func tell(_ fact: AgentTurnFact, of agentID: String) {
        calls.yield(.turn(AgentTurnParams(agentID: agentID, fact: fact)))
    }

    /// Notes a placement an agent's start carried to the host.
    func started(_ placement: AgentPlacement) {
        told[placement.agentID] = .some(placement.workspace)
    }

    /// Forgets the pane `agentID` once more, after a start that may have reached the host after its forget did.
    func forgetAgain(_ agentID: String) {
        guard told[agentID] == nil else { return }
        calls.yield(.forget(agentID))
    }
}

extension AppStore {
    /// Tells this Mac's host of the panes it does not know where yet, and of the panes that closed.
    func placeAgents() {
        let inProjects = projects.flatMap { project in
            project.tabs.flatMap { tab in
                let workspace = project.agentWorkspace(of: tab)
                return tab.orderedPanes.map { AgentPlacement(agentID: $0.agentID, workspace: workspace) }
            }
        }
        let outside = panesOutsideTabs.map { AgentPlacement(agentID: $0.agentID, workspace: nil) }
        agentPlacements.update(inProjects + outside)
    }

    /// Tells this Mac's host a fact about the turn of the agent in `pane` that only the window knows; the pane's own
    /// turn has it already, or shows it another way, as a retirement.
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel) {
        agentPlacements.tell(fact, of: pane.agentID)
    }

    /// The process of the agent in `pane` ended with `code`: its turn takes the exit, and the host is told.
    func agentExited(_ pane: PaneModel, code: Int32) {
        pane.noteExit(code: code)
        tellTurn(.exited(code: code), of: pane)
    }

    /// Where the agent of `pane` works: its tab's workspace, none outside a project.
    func agentPlacement(of pane: PaneModel) -> AgentPlacement {
        AgentPlacement(
            agentID: pane.agentID,
            workspace: owner(of: pane).map { project, tab in project.agentWorkspace(of: tab) }
        )
    }
}

extension ProjectStore {
    /// The workspace the agents of `tab` work in, as this Mac's host keeps it: the tab's own folder, which the host
    /// works out the agents' edit scope from, a gone workspace's too.
    func agentWorkspace(of tab: TabModel) -> AgentWorkspace {
        AgentWorkspace(
            project: project.root.path(percentEncoded: false),
            folder: tab.workspacePath.path(percentEncoded: false),
            id: workspace(of: tab).markerID?.uuidString
        )
    }
}
