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
        /// An agent's copy its `worktree-create` hook made, for the files of its workspace (``AgentCopyPost``): no
        /// hook of the agent, nothing ``HostAgents`` reads.
        case copy = "/copy"
    }

    package var route: Route
    /// The agent that sends it, from `X-Drakkar-Agent-Kind`: the default agent when the header is missing.
    package var agent: AgentKind
    /// The agent's pane, from `X-Drakkar-Agent`.
    package var agentID: String?
    package var body: [UInt8]

    package init(route: Route, agent: AgentKind = .defaultAgent, agentID: String?, body: [UInt8]) {
        self.route = route
        self.agent = agent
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
    /// Work that goes on past its deadline, such as a copy into an agent's copy.
    package static let accepted = HookAnswer(status: 202, body: [])
    package static let badRequest = HookAnswer(status: 400, body: [])
    package static let notFound = HookAnswer(status: 404, body: [])
}

/// What reading a hook told: the answer to the agent and the events published.
package struct HookReceipt: Sendable {
    package var answer: HookAnswer
    /// The agents' events, in the order they were told; none for a status line.
    package var events: [AgentEvent]

    package init(answer: HookAnswer, events: [AgentEvent] = []) {
        self.answer = answer
        self.events = events
    }
}

/// How a host reads one agent's hooks: its adapter's dialect, kept for the life of the host.
protocol AgentHookReader: Sendable {
    /// The event a hook's input tells, `nil` for one Drakkar does not follow.
    ///
    /// - Throws: When the body is not a hook of the agent.
    mutating func event(fromHook body: [UInt8], agentID: String?, at now: Date) throws -> AgentEvent?
    /// What a status line's input reports.
    ///
    /// - Throws: When the body is not the agent's status line input.
    func usage(fromStatusLine body: [UInt8]) throws -> AgentUsage
    /// Forgets what it keeps of `session`.
    mutating func forget(session: String)
    /// What the last hook read has to log, once.
    mutating func takeLog() -> AgentHookLog?
}

/// The agents of a host as their hooks tell: the events read from each hook, and the last of each agent.
///
/// It only follows: no hook waits on it for a decision. A hook that would get context or an edit check on the Mac
/// gets an empty answer here, which lets the agent go on as without Drakkar.
struct HostAgents {
    /// The readers by agent; a kind none reads goes to the default agent's.
    private var readers: [AgentKind: any AgentHookReader]
    private(set) var records: [String: AgentRecord] = [:]

    init(readers: [AgentKind: any AgentHookReader] = HostAgents.readers) {
        self.readers = readers
    }

    /// The agents known, oldest heard of first: the topic's snapshot.
    var snapshot: [AgentRecord] { records.values.sorted { $0.at < $1.at } }

    /// What reading a hook gives.
    struct Reading {
        /// What to tell subscribers, empty when it changed nothing they see.
        var notices: [AgentNotice]
        var answer: HookAnswer
        /// What to write to the host's log.
        var log: AgentHookLog?
    }

    /// Reads a hook, `nil` when its body is not one of its agent's or the route is no hook's.
    mutating func read(_ request: HookRequest, at now: Date) -> Reading? {
        let kind = readers[request.agent] == nil ? AgentKind.defaultAgent : request.agent
        guard var reader = readers[kind] else { return nil }
        defer { readers[kind] = reader }
        switch request.route {
        case .hook: return readHook(request, with: &reader, at: now)
        case .statusLine: return readStatusLine(request, with: &reader, at: now)
        case .copy: return nil
        }
    }

    private mutating func readHook(
        _ request: HookRequest,
        with reader: inout any AgentHookReader,
        at now: Date
    ) -> Reading? {
        let told: AgentEvent?
        do {
            told = try reader.event(fromHook: request.body, agentID: request.agentID, at: now)
        } catch {
            return nil
        }
        let log = reader.takeLog()
        guard let event = told else { return Reading(notices: [], answer: .empty, log: log) }
        var record = record(agentID: event.paneID, sessionID: event.sessionID, at: now)
        if event.subagentID == nil, let status = event.status { record.status = status }
        if event.endsSession, event.subagentID == nil {
            // The agent's next session, after a `/clear` too, starts a record of its own.
            reader.forget(session: event.sessionID)
            records[record.key] = nil
        } else if let dropped = keep(record) {
            reader.forget(session: dropped.sessionID)
        }
        return Reading(notices: [.event(event)], answer: .empty, log: log)
    }

    private mutating func readStatusLine(
        _ request: HookRequest,
        with reader: inout any AgentHookReader,
        at now: Date
    ) -> Reading? {
        guard let usage = try? reader.usage(fromStatusLine: request.body) else { return nil }
        let line = StatusLineRenderer.render(usage, segments: StatusLineSegments(), now: now)
        let answer = HookAnswer(status: 200, body: Array(line.utf8))
        guard let session = usage.sessionID else { return Reading(notices: [], answer: answer) }
        var record = record(agentID: request.agentID, sessionID: session, at: now)
        let changed = record.usage != usage
        record.usage = usage
        if let dropped = keep(record) { reader.forget(session: dropped.sessionID) }
        return Reading(notices: changed ? [.usage(agentID: request.agentID, usage)] : [], answer: answer)
    }

    /// How many agents the host keeps: one that died without its `SessionEnd` would otherwise stay for ever.
    static let limit = 256

    /// Forgets `session` in every reader and drops the agent it was the session of.
    mutating func forget(session: String) {
        for kind in readers.keys { readers[kind]?.forget(session: session) }
        for record in records.values where record.sessionID == session { records[record.key] = nil }
    }

    /// Keeps `record`, dropping the agent heard of longest ago past ``limit``.
    ///
    /// - Returns: The record dropped, whose session the reader forgets too.
    private mutating func keep(_ record: AgentRecord) -> AgentRecord? {
        records[record.key] = record
        guard records.count > Self.limit, let oldest = records.values.min(by: { $0.at < $1.at }) else { return nil }
        records[oldest.key] = nil
        return oldest
    }

    private func record(agentID: String?, sessionID: String, at now: Date) -> AgentRecord {
        var record =
            records[agentID ?? sessionID]
            ?? AgentRecord(agentID: agentID, sessionID: sessionID, status: nil, usage: nil, at: now)
        record.sessionID = sessionID
        record.at = now
        return record
    }
}
