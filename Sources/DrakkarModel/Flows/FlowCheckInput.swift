#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// When an agent asks a flow line's check: the moments a line can run at.
package enum FlowCheckMoment: Sendable, Hashable, CaseIterable {
    /// Before a tool call; a block denies the call.
    case beforeTool
    /// After a tool call that succeeded.
    case afterTool
    /// After a tool call that failed.
    case afterToolFailure
    /// The user sent a message; a block only adds context, the user's own prompt is never stopped.
    case prompt
    /// The agent is about to finish its reply.
    case beforeFinish
    /// A subagent finished.
    case roleDone
}

extension FlowToolCheck.Timing {
    /// The moment an around-tools check with this timing runs at.
    package var moment: FlowCheckMoment {
        switch self {
        case .before: .beforeTool
        case .after: .afterTool
        case .afterFailure: .afterToolFailure
        }
    }
}

/// What a flow check needs from the agent's call, read by the agent's ``FlowDialect``.
package struct FlowCheckInput: Sendable, Hashable {
    package var moment: FlowCheckMoment
    /// The agent's session; empty when the call names none.
    package var sessionID: String
    /// The tool of a tool moment.
    package var tool: String?
    /// The file the tool call touched, such as the file an edit changed.
    package var file: String?
    /// The role line whose subagent finished, `nil` for a subagent of no role of the flow.
    package var subagentRole: String?
    /// True when the agent already goes on because a check held its finish: a check holds it at
    /// most once per reply.
    package var alreadyHeld: Bool

    package init(
        moment: FlowCheckMoment,
        sessionID: String = "",
        tool: String? = nil,
        file: String? = nil,
        subagentRole: String? = nil,
        alreadyHeld: Bool = false
    ) {
        self.moment = moment
        self.sessionID = sessionID
        self.tool = tool
        self.file = file
        self.subagentRole = subagentRole
        self.alreadyHeld = alreadyHeld
    }
}
