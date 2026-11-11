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
        /// The wait of an agent's end of turn for reports of the workspaces it created: no hook of the agent either.
        case reports = "/reports"
        /// A hook of a flow line, which asks the line's check (``FlowCheckCall``): the hook of a flow plugin, not one
        /// ``HostAgents`` reads.
        case flow = "/flow"
        /// A message of an agent to Drakkar's MCP server, its tools (``HostEngine/mcpAnswer(_:)``): no hook either.
        case mcp = "/mcp"
    }

    package var route: Route
    /// The agent that sends it, from `X-Drakkar-Agent-Kind`: the default agent when the header is missing.
    package var agent: AgentKind
    /// The agent's pane, from `X-Drakkar-Agent`.
    package var agentID: String?
    package var body: [UInt8]
    /// The line a ``Route/flow`` request asks the check of, from its URL; `nil` for another route, or a request that
    /// names no line.
    package var flow: FlowCheckCall?

    package init(
        route: Route,
        agent: AgentKind = .defaultAgent,
        agentID: String?,
        body: [UInt8],
        flow: FlowCheckCall? = nil
    ) {
        self.route = route
        self.agent = agent
        self.agentID = agentID
        self.body = body
        self.flow = flow
    }
}

/// What the URL of a flow line's hook names: `/flow?line=<id>&check=<fingerprint>&limit=<seconds>`.
package struct FlowCheckCall: Sendable, Hashable {
    /// The line's id.
    package var line: String
    /// The fingerprint of the line as the hook was written (`FlowLine.checkFingerprint`), `nil` when the URL has none.
    package var check: String?
    /// The line's whole budget as the hook names it, at most the longest a line can have; `nil` when the URL has none.
    package var limit: Duration?

    /// How much longer than its budget a check may take to answer: the command is stopped at the budget.
    package static let margin = Duration.seconds(5)

    package init(line: String, check: String?, limit: Duration?) {
        self.line = line
        self.check = check
        self.limit = limit
    }

    /// Reads the query of a request's URL, `nil` without a line.
    ///
    /// The `flow` that older hooks send is ignored: the project of the agent's pane decides the flow.
    package init?(uri: String) {
        let items = URLComponents(string: "http://localhost" + uri)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let line = value("line") else { return nil }
        let longest = (FlowLine.maxTimeLimit + FlowLine.snapshotLimit).components.seconds
        self.init(
            line: line,
            check: value("check"),
            limit: value("limit").flatMap(Int64.init).map { .seconds(min(max($0, 1), longest)) }
        )
    }

    /// How long the check may take before its answer is empty: its budget, the default limit without one, and
    /// ``margin``.
    package var deadline: Duration {
        (limit ?? FlowLine.defaultTimeLimit) + Self.margin
    }
}

/// The host's answer to a hook request.
package struct HookAnswer: Sendable, Hashable {
    /// The HTTP status.
    package var status: Int
    package var body: [UInt8]
    /// What the body is, such as the agent's JSON output refusing an edit.
    package var contentType: String
    /// Called once with whether the answer was written to the agent, for an answer that counts only then, such as
    /// reports of workspaces; not part of what the answer is.
    package var settle: (@Sendable (_ written: Bool) -> Void)?

    package static func == (lhs: HookAnswer, rhs: HookAnswer) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body && lhs.contentType == rhs.contentType
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(status)
        hasher.combine(body)
        hasher.combine(contentType)
    }

    package init(status: Int, body: [UInt8], contentType: String = "text/plain; charset=utf-8") {
        self.status = status
        self.body = body
        self.contentType = contentType
    }

    /// The agent's JSON output to a hook, such as a refusal of a file edit.
    package static func json(_ body: [UInt8]) -> HookAnswer {
        HookAnswer(status: 200, body: body, contentType: "application/json")
    }

    package static let empty = HookAnswer(status: 200, body: [])
    /// Work that goes on past its deadline, such as a copy into an agent's copy.
    package static let accepted = HookAnswer(status: 202, body: [])
    package static let badRequest = HookAnswer(status: 400, body: [])
    package static let notFound = HookAnswer(status: 404, body: [])
}

/// What reading a hook told: the answer to the agent, the events published and what a hook server's reply may hold.
package struct HookReceipt: Sendable {
    /// The answer, a refusal of a file edit outside the agent's scope among them.
    package var answer: HookAnswer
    /// The agents' events, in the order they were told; none for a status line.
    package var events: [AgentEvent]
    /// What the reply to the hook may hold where a hook server answers it, such as this Mac's.
    package var reply: AgentHookReply
    /// The file the hook edits, which the answer checks against the agent's scope once the hook is read.
    var edit: EditedFile?

    package init(answer: HookAnswer, events: [AgentEvent] = [], reply: AgentHookReply = .empty) {
        self.answer = answer
        self.events = events
        self.reply = reply
    }
}

/// The file a hook of a file-editing tool edits, as the agent's tool named it.
struct EditedFile: Sendable, Hashable {
    var path: String
    /// The agent's working directory, a relative `path` is taken from; `nil` when the hook did not tell it.
    var cwd: String?
}

/// A hook's input one agent's reader parsed, outside the host's actor.
struct ParsedHook: Sendable {
    /// What the reply to the hook may hold.
    var reply: AgentHookReply
    /// The reader's own reading of the input, which only it opens.
    var input: any Sendable
    /// The file the hook edits, `nil` for a hook of no file-editing tool.
    var edit: EditedFile?
}

/// How a host reads one agent's hooks: its adapter's dialect, kept for the life of the host.
///
/// The input is parsed once, by the type, before the host's actor takes it: a large body costs the actor nothing.
protocol AgentHookReader: Sendable {
    init()
    /// Parses a hook's input.
    ///
    /// - Throws: When the body is not a hook of the agent.
    static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook
    /// What a status line's input reports.
    ///
    /// - Throws: When the body is not the agent's status line input.
    static func usage(fromStatusLine body: [UInt8]) throws -> AgentUsage
    /// The agent's output to a hook that refuses its file edit for `reason`, addressed to the agent.
    static func editRefusal(_ reason: String) -> [UInt8]
    /// The agent's output to the hook of a starting session or subagent that adds `context` at `moment`.
    static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8]
    /// How soon the agent follows up its own events.
    static var timings: AgentTimings { get }
    /// The event a parsed hook tells, `nil` for one Drakkar does not follow or another reader parsed.
    mutating func event(from hook: ParsedHook, at now: Date) -> AgentEvent?
    /// Forgets what it keeps of `session`.
    mutating func forget(session: String)
    /// What the last hook read has to log, once.
    mutating func takeLog() -> AgentHookLog?
}

/// The agents of a host as their hooks tell: the events read from each hook, and the last of each agent.
///
/// It only follows: no hook waits on it for a decision. The engine answers an edit check after the reading
/// (``HostEngine``); a hook that would get context on the Mac gets an empty answer here, which lets the agent go on
/// as without Drakkar.
struct HostAgents {
    /// The readers by agent; a kind none reads goes to the default agent's.
    private var readers: [AgentKind: any AgentHookReader]
    private(set) var records: [String: AgentRecord] = [:]

    init() {
        readers = Self.readerTypes.mapValues { $0.init() }
    }

    /// The agents known, oldest heard of first: the topic's snapshot.
    var snapshot: [AgentRecord] { records.values.sorted { $0.at < $1.at } }

    /// What reading a hook gives.
    struct Reading {
        /// What to tell subscribers, empty when it changed nothing they see.
        var notices: [AgentNotice]
        var answer: HookAnswer
        /// What the reply to a hook may hold where a hook server answers it.
        var reply: AgentHookReply = .empty
        /// What to write to the host's log.
        var log: AgentHookLog?
    }

    /// A request's body parsed by its agent's reader, before the host's actor reads it.
    enum Input: Sendable {
        case hook(ParsedHook, agent: AgentKind)
        case statusLine(AgentUsage, agent: AgentKind)

        /// The file a hook edits, `nil` for any other input.
        var edit: EditedFile? {
            if case .hook(let hook, _) = self { hook.edit } else { nil }
        }
    }

    /// The output of `agent` to a hook that refuses its file edit for `reason`.
    static func editRefusal(_ reason: String, of agent: AgentKind) -> [UInt8] {
        readerTypes[readerKind(of: agent)]?.editRefusal(reason) ?? []
    }

    /// The output of `agent` to the hook of a starting session or subagent that adds `context` at `moment`.
    static func contextOutput(_ context: String, at moment: AgentContextMoment, of agent: AgentKind) -> [UInt8] {
        readerTypes[readerKind(of: agent)]?.contextOutput(context, at: moment) ?? []
    }

    /// How soon `agent` follows up its own events.
    static func timings(of agent: AgentKind) -> AgentTimings {
        // Every kind has a reader, the default agent's at least.
        readerTypes[readerKind(of: agent)]?.timings ?? AgentTimings(wakeGrace: .zero, promptGrace: .zero)
    }

    /// The kind whose reader reads the hooks of `agent`; a kind none reads goes to the default agent's.
    private static func readerKind(of agent: AgentKind) -> AgentKind {
        readerTypes[agent] == nil ? .defaultAgent : agent
    }

    /// Parses a request's body, `nil` when it is not one of its agent's or the route is no hook's.
    static func parse(_ request: HookRequest) -> Input? {
        let kind = readerKind(of: request.agent)
        guard let reader = readerTypes[kind] else { return nil }
        switch request.route {
        case .hook:
            return (try? reader.parse(hook: request.body, agentID: request.agentID)).map { .hook($0, agent: kind) }
        case .statusLine:
            return (try? reader.usage(fromStatusLine: request.body)).map { .statusLine($0, agent: kind) }
        case .copy, .reports, .flow, .mcp:
            return nil
        }
    }

    /// Parses and reads a request, `nil` when its body is not one of its agent's or the route is no hook's.
    mutating func read(_ request: HookRequest, at now: Date) -> Reading? {
        Self.parse(request).map { read($0, agentID: request.agentID, at: now) }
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
            return readStatusLine(usage, agentID: agentID, with: &reader, at: now)
        }
    }

    private mutating func readHook(_ hook: ParsedHook, with reader: inout any AgentHookReader, at now: Date) -> Reading
    {
        let told = reader.event(from: hook, at: now)
        let log = reader.takeLog()
        guard let event = told else { return Reading(notices: [], answer: .empty, reply: hook.reply, log: log) }
        var record = record(agentID: event.paneID, sessionID: event.sessionID, at: now)
        if event.subagentID == nil, let status = event.status { record.status = status }
        // A claude started again in a shell pane may never have ended the last: its first status line is told even
        // when it reports what the last one did.
        if event.startsSession, event.subagentID == nil { record.usage = nil }
        if event.endsSession, event.subagentID == nil {
            // The agent's next session, after a `/clear` too, starts a record of its own.
            reader.forget(session: event.sessionID)
            records[record.key] = nil
        } else if let dropped = keep(record) {
            reader.forget(session: dropped.sessionID)
        }
        return Reading(notices: [.event(event)], answer: .empty, reply: hook.reply, log: log)
    }

    private mutating func readStatusLine(
        _ usage: AgentUsage,
        agentID: String?,
        with reader: inout any AgentHookReader,
        at now: Date
    ) -> Reading {
        let line = StatusLineRenderer.render(usage, segments: StatusLineSegments(), now: now)
        let answer = HookAnswer(status: 200, body: Array(line.utf8))
        // Without a session there is no agent to keep it on; it is told every time, for the limits and the pane.
        guard let session = usage.sessionID else {
            return Reading(notices: [.usage(agentID: agentID, usage)], answer: answer)
        }
        var record = record(agentID: agentID, sessionID: session, at: now)
        let changed = record.usage != usage
        record.usage = usage
        if let dropped = keep(record) { reader.forget(session: dropped.sessionID) }
        return Reading(notices: changed ? [.usage(agentID: agentID, usage)] : [], answer: answer)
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
