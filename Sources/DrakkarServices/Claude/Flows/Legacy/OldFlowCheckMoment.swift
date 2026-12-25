import DrakkarModel

/// The moments a line of the old flow format can run at.
enum OldCheckMoment: Sendable, Hashable, CaseIterable {
    /// Before a tool call; a failing check denies the call.
    case beforeTool
    /// After a tool call that succeeded.
    case afterTool
    /// After a tool call that failed.
    case afterToolFailure
    /// The user sent a message; a line only adds context, the user's own prompt is never stopped.
    case prompt
    /// The agent is about to finish its reply.
    case beforeFinish
    /// A subagent finished.
    case roleDone
}

extension OldToolCheck.Timing {
    /// The moment an around-tools check with this timing runs at.
    var moment: OldCheckMoment {
        switch self {
        case .before: .beforeTool
        case .after: .afterTool
        case .afterFailure: .afterToolFailure
        }
    }
}
