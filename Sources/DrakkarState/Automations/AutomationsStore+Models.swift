import DrakkarModel
import DrakkarProtocol

struct AgentOnMachine: Hashable {
    var agent: AgentKind
    var machine: HostID?
}

extension AutomationsStore {
    package func models(of agent: AgentKind, forRow key: String) -> [AgentModel] {
        toldModels[AgentOnMachine(agent: agent, machine: rowMachines[key])] ?? agent.models
    }

    package func readModels(of agent: AgentKind, forRow key: String) async {
        let place = AgentOnMachine(agent: agent, machine: rowMachines[key])
        guard let home = try? home(ofRow: key), let told = await home.host.models(of: agent) else { return }
        if toldModels[place] != told { toldModels[place] = told }
    }
}
