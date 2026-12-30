import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HookReceipt: Sendable {
    /// The answer, a refusal of a file edit outside the agent's scope among them.
    package var answer: HookAnswer
    /// The agents' events, in the order they were told; none for a status line.
    package var events: [AgentEvent]
    package var reply: AgentHookReply
    /// The files the hook edits, which the answer checks against the agent's scope once the hook is read.
    var edits: [EditedFile] = []

    package init(answer: HookAnswer, events: [AgentEvent] = [], reply: AgentHookReply = .empty) {
        self.answer = answer
        self.events = events
        self.reply = reply
    }
}

/// The file a hook of a file-editing tool edits, as the agent's tool named it.
package struct EditedFile: Sendable, Hashable {
    var path: String
    /// The agent's working directory, a relative `path` is taken from; `nil` when the hook did not tell it.
    var cwd: String?

    package init(path: String, cwd: String?) {
        self.path = path
        self.cwd = cwd
    }
}

/// A hook's input one agent's reader parsed, outside the host's actor.
package struct ParsedHook: Sendable {
    /// What the reply to the hook may hold.
    var reply: AgentHookReply
    /// The reader's own reading of the input, which only it opens.
    package var input: any Sendable
    var edits: [EditedFile]

    package init(reply: AgentHookReply, input: any Sendable, edits: [EditedFile] = []) {
        self.reply = reply
        self.input = input
        self.edits = edits
    }
}

/// How a host reads one agent's hooks: its adapter's dialect, kept for the life of the host.
///
/// The input is parsed once, by the type, before the host's actor takes it: a large body costs the actor nothing.
package protocol AgentHookReader: Sendable {
    init()
    /// Parses a hook's input.
    ///
    /// - Throws: When the body is not a hook of the agent.
    static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook
    /// The agent's output to a hook that refuses its file edit for `reason`, addressed to the agent.
    static func editRefusal(_ reason: String) -> [UInt8]
    /// The agent's output to the hook of a starting session or subagent that adds `context` at `moment`.
    static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8]
    static func noticeOutput(_ text: String) -> [UInt8]?
    /// The event a parsed hook tells, `nil` for one Drakkar does not follow or another reader parsed.
    mutating func event(from hook: ParsedHook, at now: Date) -> AgentEvent?
    /// Forgets what it keeps of `session`.
    mutating func forget(session: String)
    /// What the last hook read has to log, once.
    mutating func takeLog() -> AgentHookLog?
}

extension AgentHookReader {
    package static func noticeOutput(_ text: String) -> [UInt8]? { nil }
}

/// The agents of a host as their hooks tell: the events read from each hook, and the last of each agent.
///
/// It only follows: no hook waits on it for a decision. The engine answers after the reading (``HostEngine``): an
/// edit check, the context of a starting session, and the note of a move with a moved session's first prompt.
struct HostAgents {
    private var readers: [AgentKind: any AgentHookReader]
    private let adapters: HostAgentAdapters
    private(set) var records: [String: AgentRecord] = [:]
    private var names: [String: SessionNaming] = [:]

    init(adapters: HostAgentAdapters) {
        self.adapters = adapters
        readers = Dictionary(adapters.all.map { ($0.kind, $0.newHookReader()) }) { _, later in later }
    }

    /// The agents known, oldest heard of first: the topic's snapshot.
    var snapshot: [AgentRecord] { records.values.sorted { $0.at < $1.at } }

    /// What reading a hook gives.
    struct Reading {
        /// What to tell subscribers, empty when it changed nothing they see.
        var notices: [AgentNotice]
        var answer: HookAnswer
        var reply: AgentHookReply = .empty
        /// What to write to the host's log.
        var log: AgentHookLog?
    }

    /// A request's body parsed by its agent's reader, before the host's actor reads it.
    enum Input: Sendable {
        case hook(ParsedHook, agent: AgentKind)
        case statusLine(AgentUsage, agent: AgentKind)

        var edits: [EditedFile] {
            if case .hook(let hook, _) = self { hook.edits } else { [] }
        }
    }

    /// Parses a request's body, `nil` when it is not one of its agent's, no adapter runs the agent or the route is no
    /// hook's.
    static func parse(_ request: HookRequest, in adapters: HostAgentAdapters) -> Input? {
        guard let adapter = adapters[request.agent] else { return nil }
        let kind = adapter.kind
        let reader = adapter.hookReader
        switch request.route {
        case .hook:
            return (try? reader.parse(hook: request.body, agentID: request.agentID)).map { .hook($0, agent: kind) }
        case .statusLine:
            return (try? adapter.agent.usage(statusLine: Data(request.body))).map { .statusLine($0, agent: kind) }
        case .copy, .reports, .ask, .flow, .mcp, .env:
            return nil
        }
    }

    /// Parses and reads a request, `nil` when its body is not one of its agent's or the route is no hook's.
    mutating func read(_ request: HookRequest, at now: Date) -> Reading? {
        Self.parse(request, in: adapters).map { read($0, agentID: request.agentID, at: now) }
    }

    /// Reads a parsed request of the agent in the pane `agentID`.
    mutating func read(_ input: Input, agentID: String?, at now: Date) -> Reading {
        switch input {
        case .hook(let hook, let kind):
            guard var reader = readers[kind] else { return Reading(notices: [], answer: .empty) }
            defer { readers[kind] = reader }
            return readHook(hook, with: &reader, at: now)
        case .statusLine(let usage, let kind):
            guard var reader = readers[kind] else { return Reading(notices: [], answer: .empty) }
            defer { readers[kind] = reader }
            return readStatusLine(usage, of: kind, agentID: agentID, with: &reader, at: now)
        }
    }

    private mutating func readHook(_ hook: ParsedHook, with reader: inout any AgentHookReader, at now: Date) -> Reading
    {
        let told = reader.event(from: hook, at: now)
        let log = reader.takeLog()
        guard let event = told else { return Reading(notices: [], answer: .empty, reply: hook.reply, log: log) }
        for forgotten in keepRecord(of: event, at: now) { reader.forget(session: forgotten) }
        return Reading(notices: [.event(event)], answer: .empty, reply: hook.reply, log: log)
    }

    mutating func take(_ notice: AgentNotice, at now: Date) -> [AgentNotice] {
        switch notice {
        case .event(let event):
            for forgotten in keepRecord(of: event, at: now) { readers[event.agent]?.forget(session: forgotten) }
            return [notice]
        case .usage(let agentID, let kind, let usage):
            return read(.statusLine(usage, agent: kind), agentID: agentID, at: now).notices
        case .turn, .caution, .flowRefusals, .titled, .gone:
            return [notice]
        }
    }

    mutating func resume(_ agent: TerminalAgent, at now: Date) {
        guard records[agent.agentID] == nil, let session = agent.sessionID else { return }
        _ = keep(record(of: agent.kind, agentID: agent.agentID, sessionID: session, at: now))
    }

    private mutating func keepRecord(of event: AgentEvent, at now: Date) -> [String] {
        var record = record(of: event.agent, agentID: event.paneID, sessionID: event.sessionID, at: now)
        if event.subagentID == nil, let status = event.status { record.status = status }
        if event.subagentID == nil { record.title = title(of: record, after: event) }
        // A claude started again in a shell pane may never have ended the last: its first status line is told even
        // when it reports what the last one did.
        if event.startsSession, event.subagentID == nil { record.usage = nil }
        if event.endsSession, event.subagentID == nil {
            // The agent's next session, after a `/clear` too, starts a record of its own.
            drop(record.key)
            return [event.sessionID]
        }
        return [keep(record)?.sessionID].compactMap(\.self)
    }

    private mutating func title(of record: AgentRecord, after event: AgentEvent) -> String? {
        var naming = names[record.key] ?? SessionNaming(missedStart: !event.startsConversation)
        naming.take(event)
        names[record.key] = naming
        return naming.listed
    }

    func untitledSession(of key: String) -> AgentSession? {
        guard let record = records[key], let agent = record.agent, names[key]?.hasTitle != true else { return nil }
        return AgentSession(agent: agent, id: record.sessionID)
    }

    mutating func take(_ title: SessionTitle, of session: AgentSession, by key: String) -> Bool {
        guard let record = records[key], record.sessionID == session.id, record.agent == session.agent else {
            return false
        }
        var naming = names[key] ?? SessionNaming(missedStart: true)
        naming.take(title)
        names[key] = naming
        records[key]?.title = naming.listed
        return record.title != naming.listed
    }

    private mutating func drop(_ key: String) {
        records[key] = nil
        names[key] = nil
    }

    private mutating func readStatusLine(
        _ usage: AgentUsage,
        of kind: AgentKind,
        agentID: String?,
        with reader: inout any AgentHookReader,
        at now: Date
    ) -> Reading {
        // The window's status bar shows the usage; the agent's own line prints nothing of Drakkar's.
        // Without a session there is no agent to keep it on; it is told every time, for the limits and the pane.
        guard let session = usage.sessionID else {
            return Reading(notices: [.usage(agentID: agentID, agent: kind, usage)], answer: .empty)
        }
        var record = record(of: kind, agentID: agentID, sessionID: session, at: now)
        let changed = record.usage != usage
        record.usage = usage
        if let dropped = keep(record) { reader.forget(session: dropped.sessionID) }
        return Reading(notices: changed ? [.usage(agentID: agentID, agent: kind, usage)] : [], answer: .empty)
    }

    /// How many agents the host keeps: one that died without its `SessionEnd` would otherwise stay for ever.
    static let limit = 256

    /// Forgets `session` in every reader and drops the agent it was the session of.
    mutating func forget(session: String) {
        for kind in readers.keys { readers[kind]?.forget(session: session) }
        for record in records.values where record.sessionID == session { drop(record.key) }
    }

    mutating func forget(pane agentID: String) { drop(agentID) }

    /// Keeps `record`, dropping the agent heard of longest ago past ``limit``.
    ///
    /// - Returns: The record dropped, whose session the reader forgets too.
    private mutating func keep(_ record: AgentRecord) -> AgentRecord? {
        records[record.key] = record
        guard records.count > Self.limit, let oldest = records.values.min(by: { $0.at < $1.at }) else { return nil }
        drop(oldest.key)
        return oldest
    }

    private mutating func record(of agent: AgentKind, agentID: String?, sessionID: String, at now: Date) -> AgentRecord
    {
        var record =
            records[agentID ?? sessionID]
            ?? AgentRecord(agentID: agentID, sessionID: sessionID, status: nil, usage: nil, at: now)
        record.agent = agent
        if record.sessionID != sessionID {
            record.title = nil
            names[record.key] = nil
        }
        record.sessionID = sessionID
        record.at = now
        return record
    }
}

extension SessionNaming {
    fileprivate var listed: String? { shown.flatMap(AgentTurn.listedLine) }
}
