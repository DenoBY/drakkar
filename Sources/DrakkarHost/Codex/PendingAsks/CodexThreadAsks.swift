import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct CodexThreadAsks: Sendable {
    enum Step: Sendable {
        case appeared(PendingAsk)
        case closed(PendingAsk.ID)
    }

    struct Open: Sendable {
        /// The server's id of the request, the same for every client.
        let request: JSONValue
        let ask: CodexAsk
    }

    let thread: String
    let seat: AgentSeat
    private var folder: String?
    private var status = CodexThreadStatus.other
    /// The edits of the running turn: a request about them names only their item.
    private var changes: [String: [JSONValue]] = [:]
    private(set) var open: [PendingAsk.ID: Open] = [:]

    init(thread: String, seat: AgentSeat) {
        self.thread = thread
        self.seat = seat
    }

    /// Whether the thread went on: nothing more comes until it waits again.
    var isOver: Bool { status != .waiting && open.isEmpty }

    /// Subscribes to the thread without a setting of ours; what it waits for already comes once more after the answer.
    ///
    /// Only the last turn comes along: a long conversation is larger than a message may be.
    static func subscription(to thread: String) -> CodexQuestion {
        CodexQuestion(
            method: "thread/resume",
            parameters: [
                "threadId": .string(thread), "excludeTurns": true,
                "initialTurnsPage": ["limit": 1, "sortDirection": "desc", "itemsView": "full"],
            ]
        )
    }

    mutating func subscribed(_ answer: JSONValue) {
        folder = (answer["cwd"] ?? answer["thread"]?["cwd"])?.stringValue
        status = CodexThreadStatus(answer["thread"]?["status"]) ?? .other
        for turn in answer["initialTurnsPage"]?["data"]?.arrayValue ?? [] {
            for item in turn["items"]?.arrayValue ?? [] { note(item) }
        }
    }

    mutating func take(_ message: JSONValue, at now: Date) -> [Step] {
        guard let method = message["method"]?.stringValue, let parameters = message["params"],
            // A subagent's requests come to every client of the server.
            parameters["threadId"]?.stringValue == thread
        else { return [] }
        if let request = message["id"] { return take(method, parameters, as: request, at: now) }
        switch method {
        case "thread/status/changed":
            status = CodexThreadStatus(parameters["status"]) ?? .other
        case "item/started":
            if let item = parameters["item"] { note(item) }
        case "item/fileChange/patchUpdated":
            if let item = parameters["itemId"]?.stringValue { changes[item] = parameters["changes"]?.arrayValue }
        case "serverRequest/resolved":
            guard let id = open.first(where: { $0.value.request == parameters["requestId"] })?.key else { return [] }
            open[id] = nil
            return [.closed(id)]
        default:
            break
        }
        return []
    }

    mutating func forget(_ id: PendingAsk.ID) { open[id] = nil }

    private mutating func note(_ item: JSONValue) {
        guard item["type"]?.stringValue == "fileChange", let id = item["id"]?.stringValue else { return }
        changes[id] = item["changes"]?.arrayValue
    }

    private mutating func take(
        _ method: String,
        _ parameters: JSONValue,
        as request: JSONValue,
        at now: Date
    ) -> [Step] {
        let edits = parameters["itemId"]?.stringValue.flatMap { changes[$0] }
        guard !open.values.contains(where: { $0.request == request }),
            let ask = CodexAsk(method, parameters, in: folder, changes: edits)
        else { return [] }
        let pending = PendingAsk(
            agent: .codex,
            seat: seat,
            subagentID: thread == seat.session ? nil : thread,
            receivedAt: parameters["startedAtMs"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now,
            content: ask.content,
            offers: ask.offers
        )
        open[pending.id] = Open(request: request, ask: ask)
        return [.appeared(pending)]
    }
}
