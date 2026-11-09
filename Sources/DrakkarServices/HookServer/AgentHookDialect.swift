import DrakkarModel
import Foundation
import Synchronization
import os

/// How the hook server reads one agent's hook requests and writes the replies its hooks understand.
///
/// Each adapter brings one (`AgentAdapter.hookDialect`); the server picks it by the request's
/// ``HookHeader/agentKind``.
package protocol AgentHookDialect: Sendable {
    /// Reads the agent's hook events and translates them, in the order they come.
    associatedtype Translator: AgentHookTranslator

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
    ///   - body: A hook ``AgentHookTranslator/reply(to:)`` gave ``AgentHookReply/editCheck``.
    ///   - scope: Where the agent may edit.
    /// - Returns: The refusal, `nil` when the edit may go ahead.
    func editRefusal(for body: Data, scope: AgentEditScope) -> Data?
}

/// Turns one agent's hook requests into ``AgentEvent``s, keeping what one hook alone does not tell.
package protocol AgentHookTranslator: Sendable {
    /// A hook request, read.
    associatedtype Hook: Sendable

    /// A translator that has seen no hooks yet.
    init()

    /// Reads the body of a hook request.
    ///
    /// - Parameters:
    ///   - body: The hook's input as the agent sent it.
    ///   - agentID: The pane from ``HookHeader/agent``, `nil` when the request named none.
    ///   - receivedAt: When the request came.
    /// - Returns: The hook.
    /// - Throws: When the body is not a hook of the agent.
    static func read(_ body: Data, agentID: String?, receivedAt: Date) throws -> Hook

    /// Returns what the reply to `hook` holds besides nothing.
    static func reply(to hook: Hook) -> AgentHookReply

    /// Returns the agent event `hook` tells, `nil` for one Drakkar does not follow.
    mutating func translate(_ hook: Hook) -> AgentEvent?

    /// Forgets what it keeps of `session`, whose process is gone without telling.
    mutating func forget(session: String)

    /// What the last hook translated has to log, once.
    mutating func takeLog() -> AgentHookLog?
}

extension AgentHookTranslator {
    /// Nothing: a translator that keeps no lists has nothing of its own to log.
    package mutating func takeLog() -> AgentHookLog? { nil }
}

/// What the reply to a hook may hold.
package enum AgentHookReply: Sendable, Hashable {
    /// Nothing: Drakkar watches and never decides.
    case empty
    /// Context for the session or subagent that starts (the event's ``AgentEvent/contextMoment``).
    case context
    /// A refusal of a file edit outside the agent's edit scope.
    case editCheck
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
            preconditionFailure("The hook server reads no hooks without the default agent's dialect")
        }
        self.dialects = dialects
        self.defaultDialect = defaultDialect
    }

    /// The dialect of `kind`; the default agent's for a kind none speaks.
    package subscript(kind: AgentKind) -> any AgentHookDialect {
        dialects[kind] ?? defaultDialect
    }

    /// A translation of each agent's hook events.
    func translations() -> [AgentKind: any AgentHookTranslation] {
        dialects.mapValues { $0.makeTranslation() }
    }
}

extension AgentHookDialect {
    /// A translation of the agent's hook events, which the hook server keeps for as long as it runs.
    func makeTranslation() -> any AgentHookTranslation {
        LockedHookTranslation<Translator>()
    }
}

/// The result of a hook request read and translated.
struct AgentHookReading: Sendable {
    /// The event published, `nil` for a hook Drakkar does not follow.
    let event: AgentEvent?
    let reply: AgentHookReply
}

/// One agent's hook events, translated in the order they are read.
protocol AgentHookTranslation: Sendable {
    /// Reads `body`, publishes the event it tells, and returns it with what the reply holds.
    ///
    /// `publish` runs under the translation's lock, so events go out in the order they were translated.
    ///
    /// - Throws: When the body is not a hook of the agent.
    func translate(
        _ body: Data,
        agentID: String?,
        receivedAt: Date,
        publish: (AgentEvent) -> Void
    ) throws -> AgentHookReading

    func forget(session: String)
}

/// An ``AgentHookTranslation`` that reads outside its lock and translates under it.
final class LockedHookTranslation<Translator: AgentHookTranslator>: AgentHookTranslation {
    private let translator = Mutex(Translator())
    private static var log: Logger { Logger(subsystem: "dev.drakkar", category: "hooks") }

    func translate(
        _ body: Data,
        agentID: String?,
        receivedAt: Date,
        publish: (AgentEvent) -> Void
    ) throws -> AgentHookReading {
        let hook = try Translator.read(body, agentID: agentID, receivedAt: receivedAt)
        let (event, log) = translator.withLock { translator in
            let event = translator.translate(hook)
            if let event { publish(event) }
            return (event, translator.takeLog())
        }
        if let log {
            Self.log.info("\(log.message, privacy: .public), \(log.detail, privacy: .private)")
        }
        return AgentHookReading(event: event, reply: Translator.reply(to: hook))
    }

    func forget(session: String) {
        translator.withLock { $0.forget(session: session) }
    }
}
