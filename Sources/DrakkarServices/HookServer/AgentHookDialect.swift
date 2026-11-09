import DrakkarModel
import Foundation

/// How the hook server answers one agent's hooks: the replies its hooks understand.
///
/// The hooks' events, and what each reply may hold, are read by this Mac's host (``HookReceiver``), as a server's
/// host reads them.
///
/// Each adapter brings one (`AgentAdapter.hookDialect`); the server picks it by the request's
/// ``HookHeader/agentKind``.
package protocol AgentHookDialect: Sendable {
    /// Reads what the agent's status line posts to `/statusline`.
    ///
    /// - Parameter body: The status line input as the agent passed it.
    /// - Returns: The usage it reports.
    /// - Throws: When the body is not the agent's status line input.
    func usage(statusLine body: Data) throws -> AgentUsage

    /// Returns the reply body of the hook that starts a session or a subagent, adding `context` to it.
    ///
    /// - Parameters:
    ///   - context: The text to add before the first prompt.
    ///   - moment: What starts.
    /// - Returns: The hook's output.
    func contextOutput(_ context: String, at moment: AgentContextMoment) -> Data

    /// Returns the reply body refusing the file edit in `body` outside `scope`.
    ///
    /// - Parameters:
    ///   - body: A hook whose reading's reply is ``AgentHookReply/editCheck``.
    ///   - scope: Where the agent may edit.
    /// - Returns: The refusal, `nil` when the edit may go ahead.
    func editRefusal(for body: Data, scope: AgentEditScope) -> Data?
}

/// The agents' hook dialects, by kind.
package struct AgentHookDialects: Sendable {
    private let dialects: [AgentKind: any AgentHookDialect]
    private let defaultDialect: any AgentHookDialect

    /// Makes the set.
    ///
    /// - Precondition: `dialects` holds the dialect of ``AgentKind/defaultAgent``.
    package init(_ dialects: [AgentKind: any AgentHookDialect]) {
        guard let defaultDialect = dialects[.defaultAgent] else {
            preconditionFailure("The hook server answers no hooks without the default agent's dialect")
        }
        self.dialects = dialects
        self.defaultDialect = defaultDialect
    }

    /// The dialect of `kind`; the default agent's for a kind none speaks.
    package subscript(kind: AgentKind) -> any AgentHookDialect {
        dialects[kind] ?? defaultDialect
    }
}
