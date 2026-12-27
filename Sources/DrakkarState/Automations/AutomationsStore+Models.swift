import DrakkarModel

extension AutomationsStore {
    package func models(of agent: AgentKind, forRow key: String) -> [AgentModel] {
        agentModels.models(of: agent, on: rowMachines[key])
    }

    package func readModels(of agent: AgentKind, forRow key: String) async {
        guard let home = try? home(ofRow: key) else { return }
        await agentModels.read(agent, on: rowMachines[key], from: home.host.client)?.value
    }
}
