import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A request to the host's hook listener from an agent on its machine, the token checked.
package struct HookRequest: Sendable {
    /// What the request posts.
    package enum Route: String, Sendable {
        /// A hook's input.
        case hook = "/hook"
        /// A status line's input.
        case statusLine = "/statusline"
    }

    package var route: Route
    /// The agent's pane, from `X-Drakkar-Agent`.
    package var agentID: String?
    package var body: [UInt8]

    package init(route: Route, agentID: String?, body: [UInt8]) {
        self.route = route
        self.agentID = agentID
        self.body = body
    }
}

/// The host's answer to a hook request.
package struct HookAnswer: Sendable, Hashable {
    /// The HTTP status.
    package var status: Int
    package var body: [UInt8]

    package static let empty = HookAnswer(status: 200, body: [])
    package static let badRequest = HookAnswer(status: 400, body: [])
}

/// The agents of a host as their hooks tell: the events read from each hook, and the last of each agent.
///
/// It only follows: no hook waits on it for a decision. A hook that would get context or an edit check on the Mac
/// gets an empty answer here, which lets the agent go on as without Drakkar.
struct HostAgents {
    private var translator = ClaudeHookTranslator()
    private(set) var records: [String: AgentRecord] = [:]

    /// The agents known, oldest heard of first: the topic's snapshot.
    var snapshot: [AgentRecord] { records.values.sorted { $0.at < $1.at } }

    /// Reads a hook, `nil` when its body is not one.
    ///
    /// - Returns: What to tell subscribers, empty when it changed nothing they see, and the answer.
    mutating func read(_ request: HookRequest, at now: Date) -> (notices: [AgentNotice], answer: HookAnswer)? {
        switch request.route {
        case .hook:
            guard var hook = try? ClaudeHookEvent(json: Data(request.body), agentID: request.agentID) else { return nil }
            hook.receivedAt = now
            guard let event = translator.translate(hook) else { return ([], .empty) }
            var record = record(agentID: event.paneID, sessionID: event.sessionID, at: now)
            if event.subagentID == nil, let status = event.status { record.status = status }
            if event.endsSession, event.subagentID == nil {
                // The agent's next session, after a `/clear` too, starts a record of its own.
                translator.forget(session: event.sessionID)
                records[record.key] = nil
            } else {
                keep(record)
            }
            return ([.event(event)], .empty)
        case .statusLine:
            guard let usage = try? ClaudeStatusLineInput.usage(json: Data(request.body)) else { return nil }
            let line = StatusLineRenderer.render(usage, segments: StatusLineSegments(), now: now)
            let answer = HookAnswer(status: 200, body: Array(line.utf8))
            guard let session = usage.sessionID else { return ([], answer) }
            var record = record(agentID: request.agentID, sessionID: session, at: now)
            let changed = record.usage != usage
            record.usage = usage
            keep(record)
            return (changed ? [.usage(agentID: request.agentID, usage)] : [], answer)
        }
    }

    /// How many agents the host keeps: one that died without its `SessionEnd` would otherwise stay for ever.
    static let limit = 256

    private mutating func keep(_ record: AgentRecord) {
        records[record.key] = record
        guard records.count > Self.limit, let oldest = records.values.min(by: { $0.at < $1.at }) else { return }
        records[oldest.key] = nil
    }

    private func record(agentID: String?, sessionID: String, at now: Date) -> AgentRecord {
        var record = records[agentID ?? sessionID]
            ?? AgentRecord(agentID: agentID, sessionID: sessionID, status: nil, usage: nil, at: now)
        record.sessionID = sessionID
        record.at = now
        return record
    }
}
