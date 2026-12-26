import DrakkarModel

/// Tells which agents the machine of a project's place has.
@MainActor
protocol ProjectMachineAgents: AnyObject {
    /// The agents that can start on the server of `project`'s place; `nil` for a project of this Mac.
    func agents(onServerOf project: ProjectModel) -> [AgentKind]?
}

extension AppStore: ProjectMachineAgents {
    func agents(onServerOf project: ProjectModel) -> [AgentKind]? {
        guard let (host, _) = project.services.server else { return nil }
        let server = machines.serverName(of: host).flatMap(machines.server(named:))
        let offered = AgentKind.offered(for: .servers)
        return server.map { $0.startableAgents.filter(offered.contains) } ?? offered
    }
}
