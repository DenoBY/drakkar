/// What an agent runs without in its tab while it works, which the user has to know: the strip under its terminal
/// tells it until the agent starts again.
package enum AgentCaution: Codable, Hashable, Sendable {
    /// The agent didn't accept Drakkar's hooks: the flow's checks don't run, and its status is not told.
    case hooksRefused
    /// The agent didn't take the hooks of its flow and works without them: what it said.
    case flowRefused(String)
    case hooksLeftOut(names: [String], firstAnswer: String)

    package init?(refusals: [FlowRefusal]) {
        if let all = refusals.first(where: { $0.line == nil }) {
            self = .flowRefused(all.answer)
            return
        }
        let hooks = refusals.compactMap { refusal in
            refusal.line.flatMap { FlowPlace.parse($0, agents: AgentKind.agents)?.place }
                .flatMap { $0.kind == .hook ? (name: $0.name, answer: refusal.answer) : nil }
        }
        guard let first = hooks.first else { return nil }
        self = .hooksLeftOut(names: hooks.map(\.name), firstAnswer: first.answer)
    }
}
