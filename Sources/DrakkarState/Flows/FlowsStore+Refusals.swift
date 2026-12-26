import DrakkarModel
import Foundation

/// A line an agent did not take, as the line was then: a line changed since may do.
struct RefusedFlowLine: Sendable, Hashable {
    var line: FlowLine
    var answer: String
}

extension FlowsStore {
    /// Takes what an agent of the kind `agent` that started in the project at `root` did not take of its flow, in place of
    /// what the ones before it did not.
    func take(_ refusals: [FlowRefusal], of agent: AgentKind, inProject root: URL) {
        let loaded = [flow(forProject: root), defaultFlow].compactMap(\.self)
        for ref in refused.keys where loaded.contains(where: { $0.slug == ref.flow }) {
            if refused[ref]?.line.agent == agent { refused[ref] = nil }
        }
        let whole = refusals.first { $0.line == nil }?.answer
        if let session = loaded.first { refusedHooks[session.slug, default: [:]][agent] = whole }
        for refusal in refusals {
            guard let id = refusal.line,
                let flow = loaded.first(where: { runnable($0).line(id)?.enabled == true }), let line = flow.line(id)
            else { continue }
            refused[FlowLineRef(flow: flow.slug, line: id)] = RefusedFlowLine(line: line, answer: refusal.answer)
        }
    }

    /// What the agent of line `id` of `flow` said as it refused the line, `nil` for a line it took, one that is off and
    /// one changed since.
    package func refusal(of id: String, in flow: String) -> String? {
        guard let seen = refused[FlowLineRef(flow: flow, line: id)], let line = self.flow(flow).map(runnable)?.line(id),
            line.enabled,
            line.text == seen.line.text, line.files == seen.line.files
        else { return nil }
        return seen.answer
    }

    /// Characters of the rules of `flow` each agent leaves out of a session as they are longer than it takes, for the
    /// agents that do.
    package func cutRules(of flow: Flow) -> [FlowRulesCut] {
        let own = runnable(flow)
        let session = defaultFlow.flatMap { $0.slug == flow.slug ? nil : runnable($0).adding(own) } ?? own
        return rulesLimits.compactMap { agent, limit in
            guard let rules = FlowRulesContext(flow: session, agent: agent, limit: limit), rules.omitted > 0 else {
                return nil
            }
            return FlowRulesCut(agent: agent, limit: limit, omitted: rules.omitted)
        }
    }
}

package struct FlowRulesCut: Sendable, Hashable {
    package var agent: AgentKind
    package var limit: Int
    package var omitted: Int
}
