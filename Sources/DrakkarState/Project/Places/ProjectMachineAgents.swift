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
    /// The agents that can start on the server of `project`'s place; `nil` for a project of this Mac.
    func agents(onServerOf project: ProjectModel) -> [AgentKind]?
}

extension AppStore: ProjectMachineAgents {
    func agents(onServerOf project: ProjectModel) -> [AgentKind]? {
        guard let (host, _) = project.services.server else { return nil }
        let offered = AgentKind.offered(for: .servers)
        return server(host).map { $0.startableAgents.filter(offered.contains) } ?? offered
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

    /// A server that was given no agents yet, or is gone from the list, tells nothing of them: all are offered.
    private func agentChoices(for ability: AgentAbility, on server: SavedServer?) -> [AgentKind] {
        let able = AgentKind.offered(for: ability, onServer: true)
        guard let startable = server?.startableAgents, !startable.isEmpty else {
            return able.leading(with: settings.mainAgent)
        }
        return startable.filter(able.contains).leading(with: settings.mainAgent)
    }
}
