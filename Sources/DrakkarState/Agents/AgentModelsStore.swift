import DrakkarModel
import DrakkarProtocol
import Observation

@MainActor
@Observable
package final class AgentModelsStore {
    private struct Place: Hashable {
        var agent: AgentKind
        var machine: HostID?
    }

    private var told: [Place: ToldAgentModels] = [:]
    @ObservationIgnored private var toldAt: [Place: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var reading: [Place: Task<Void, Never>] = [:]
    @ObservationIgnored private let freshness: Duration

    package init(freshness: Duration = .seconds(600)) {
        self.freshness = freshness
    }

    /// The models of `agent` on `machine`, `nil` for this Mac; Drakkar's own list until its program told them.
    package func models(of agent: AgentKind, on machine: HostID?) -> [AgentModel] {
        told[Place(agent: agent, machine: machine)]?.models ?? agent.models
    }

    package func defaultModel(of agent: AgentKind, on machine: HostID?) -> AgentModel? {
        told[Place(agent: agent, machine: machine)]?.defaultModel
    }

    @discardableResult
    func read(_ agent: AgentKind, on machine: HostID?, from client: HostClient) -> Task<Void, Never>? {
        let place = Place(agent: agent, machine: machine)
        if let running = reading[place] { return running }
        if let last = toldAt[place], last.duration(to: .now) < freshness { return nil }
        let task = Task {
            let answer = await client.models(of: agent)
            reading[place] = nil
            if let answer { note(answer, of: agent, on: machine) }
        }
        reading[place] = task
        return task
    }

    func note(_ answer: ToldAgentModels, of agent: AgentKind, on machine: HostID?) {
        let place = Place(agent: agent, machine: machine)
        toldAt[place] = .now
        if told[place] != answer { told[place] = answer }
    }
}
