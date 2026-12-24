/// An agent's change of a flow's line that waits for the user's answer; every line waits, whether it runs something or
/// only tells the agents how to work.
package typealias FlowRequest = AgentRequest<FlowLineChange>

package struct FlowLineChange: AgentRequestChange {
    package enum Kind: Sendable, Hashable, Codable {
        /// The line is new: it is in the flow already, and does not work.
        case add(FlowLine)
        case save(FlowLine)
        case delete
    }

    package var flow: String
    package var line: String
    package var kind: Kind

    package init(flow: String, line: String, kind: Kind) {
        self.flow = flow
        self.line = line
        self.kind = kind
    }

    /// `line` in place of the one in `flow`, without the files of its skill, which an agent's tools never change.
    package static func saving(_ line: FlowLine, in flow: String) -> FlowLineChange {
        var asked = line
        if case .skill(var skill) = asked.kind {
            skill.files = []
            asked.kind = .skill(skill)
        }
        return FlowLineChange(flow: flow, line: line.id, kind: .save(asked))
    }

    package var subject: FlowLineRef { FlowLineRef(flow: flow, line: line) }

    package var isAddition: Bool {
        if case .add = kind { true } else { false }
    }

    /// The line it puts in place of `current`, a skill keeping the files it has now; `nil` when it puts none.
    package func proposed(over current: FlowLine) -> FlowLine? {
        guard case .save(var line) = kind else { return nil }
        if case .skill(var skill) = line.kind, case .skill(let now) = current.kind {
            skill.files = now.files
            skill.isFolder = now.isFolder
            line.kind = .skill(skill)
        }
        return line
    }

    package func verb(over current: FlowLine) -> AgentRequestVerb {
        guard let proposed = proposed(over: current) else { return isAddition ? .add : .remove }
        var switched = current
        switched.enabled = proposed.enabled
        guard switched == proposed else { return .change }
        return proposed.enabled ? .turnOn : .turnOff
    }
}
