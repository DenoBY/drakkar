import DrakkarCore
import DrakkarModel
import DrakkarProtocol

@MainActor
protocol MachineAgents: AnyObject {
    /// The agents that work with `ability` on the server `host`, of those that can start there; on this Mac for `nil`,
    /// of those installed. The main one is first.
    func agentChoices(for ability: AgentAbility, on host: HostID?) -> [AgentKind]
}

/// Tells which agents the machine of a project's place has.
@MainActor
protocol ProjectMachineAgents: MachineAgents {
    var agentModels: AgentModelsStore { get }
    /// The agents that can start on the server of `project`'s place; `nil` for a project of this Mac.
    func agents(onServerOf project: ProjectModel) -> [AgentKind]?
}

extension AppStore: ProjectMachineAgents {
    func agents(onServerOf project: ProjectModel) -> [AgentKind]? {
        guard let (host, _) = project.services.server else { return nil }
        return agentChoices(for: .servers, on: server(host))
    }

    func agentChoices(for ability: AgentAbility, on host: HostID?) -> [AgentKind] {
        guard let host else { return agentPrograms.choices(for: ability) }
        return agentChoices(for: ability, on: server(host))
    }

    package func agentChoices(for ability: AgentAbility, onServerNamed name: String) -> [AgentKind] {
        agentChoices(for: ability, on: machines.server(named: name))
    }

    private func server(_ host: HostID) -> SavedServer? {
        machines.serverName(of: host).flatMap(machines.server(named:))
    }

    /// A server gone from the list tells nothing of its agents: all are offered.
    private func agentChoices(for ability: AgentAbility, on server: SavedServer?) -> [AgentKind] {
        let able = AgentKind.offered(for: ability, onServer: true)
        let there = server.map { $0.startableAgents.filter(able.contains) } ?? able
        return there.leading(with: settings.mainAgent)
    }
}
