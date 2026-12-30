import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The numbers of the calls a device may make", .hangGuard)
struct DeviceNumbersTests {
    /// JSON whose whole numbers stay whole: `JSONValue` keeps them as `Double`.
    private indirect enum Params: Codable, Sendable {
        case null
        case flag(Bool)
        case whole(Int)
        case number(Double)
        case text(String)
        case list([Params])
        case object([String: Params])

        init(_ params: some Encodable) throws {
            self = try JSONDecoder().decode(Params.self, from: Data(try RPCCoding.encodeWhole(params)))
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let flag = try? container.decode(Bool.self) {
                self = .flag(flag)
            } else if let whole = try? container.decode(Int.self) {
                self = .whole(whole)
            } else if let number = try? container.decode(Double.self) {
                self = .number(number)
            } else if let text = try? container.decode(String.self) {
                self = .text(text)
            } else if let list = try? container.decode([Params].self) {
                self = .list(list)
            } else {
                self = .object(try container.decode([String: Params].self))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .flag(let flag): try container.encode(flag)
            case .whole(let whole): try container.encode(whole)
            case .number(let number): try container.encode(number)
            case .text(let text): try container.encode(text)
            case .list(let list): try container.encode(list)
            case .object(let object): try container.encode(object)
            }
        }

        /// The params with each number in turn replaced by `extreme`.
        func each(_ extreme: Int) -> [Params] {
            switch self {
            case .null, .flag, .text: []
            case .whole, .number: [.whole(extreme)]
            case .list(let list):
                list.indices.flatMap { index in
                    list[index].each(extreme).map { changed in
                        var list = list
                        list[index] = changed
                        return .list(list)
                    }
                }
            case .object(let object):
                object.sorted { $0.key < $1.key }.flatMap { key, value in
                    value.each(extreme).map { changed in .object(object.merging([key: changed]) { $1 }) }
                }
            }
        }
    }

    private static let extremes = [Int.min, -1, 1 << 52, Int.max]

    /// Each call with every number it can carry.
    private static func calls(project: String) throws -> [(method: String, params: Params)] {
        let (id, date) = (UUID(), Date(timeIntervalSince1970: 1))
        let session = TerminalSessionID(rawValue: "gone")
        let size = TerminalSize(cols: 80, rows: 24)
        let here = WorkspaceAddress.agent("gone")
        let run = AutomationRun(
            id: id,
            automationID: id,
            status: .done,
            startedAt: date,
            finishedAt: date,
            tokens: AutomationTokens(input: 1, output: 1)
        )
        let task = BacklogTask(number: 1, title: "t", status: .done, createdAt: date, doneAt: date)
        let backlog = BacklogChanges(
            tasks: [.added(task, after: 1), .updated(task), .removed(1)],
            nextNumber: 2,
            removedCreatedAt: [1: date]
        )
        let rows = [DiffExcerpt.Row(kind: .added, text: "a", line: 1)]
        let note = LineNote(
            note: ReviewNote(path: "a", line: 1, code: "", text: "t", endLine: 2, block: "```\na\n```"),
            onRemovedLine: false,
            rowLine: 2,
            rows: rows
        )
        let range = NoteRange(excerpt: DiffExcerpt(path: "a", rows: rows), block: "a")
        let place = NoteDraft.Place(line: 1, onRemovedLine: false, note: note, range: range)
        let notes = CopyReviewNotes(notes: [note], drafts: ["a": NoteDraft(place: place, text: "t")])
        let row = try JSONDecoder().decode(
            InboxPlace.self,
            from: Data(#"{"needsAnswer":false,"createdAt":1,"id":"\#(id.uuidString)"}"#.utf8)
        )
        let answer = PendingAskAnswerParams(id: id, answer: .replies([.init(options: [0])]))
        func call(_ method: String, _ params: some Encodable) throws -> (String, Params) {
            (method, try Params(params))
        }
        var calls = [
            try call(
                RPCMethod.initialize.name,
                InitializeParams(
                    protocolVersion: ProtocolVersion.current,
                    build: "b",
                    client: ClientInfo(kind: .ios, id: "i", name: "n"),
                    capabilities: [],
                    connection: id
                )
            ),
            try call(RPCMethod.eventsSubscribe.name, EventsSubscribeParams(topics: [.backlog], since: 0)),
            try call(RPCMethod.eventsUnsubscribe.name, EventsUnsubscribeParams(topics: [.backlog])),
            try call(RPCMethod.agentPendingAsk.name, PendingAskParams(id: id)),
            try call(RPCMethod.agentAnswerAsk.name, answer),
            try call(RPCMethod.agentReturnAsk.name, PendingAskParams(id: id)),
            try call(
                RPCMethod.agentBegin.name,
                AgentBeginParams(what: .backlogTask(project: ProjectID(), number: 1), text: "t")
            ),
            try call(RPCMethod.agentFileUpload.name, AgentFileParams(name: "a", upload: 1)),
            try call(RPCMethod.agentModelSet.name, AgentModelParams(agentID: "gone", model: "m")),
            try call(RPCMethod.agentSay.name, AgentSayParams(agentID: "gone", text: "t")),
            try call(RPCMethod.agentInterrupt.name, AgentInterruptParams(agentID: "gone")),
            try call(RPCMethod.agentQueueSend.name, AgentQueueSendParams(agentID: "gone")),
            try call(RPCMethod.agentClose.name, AgentCloseParams(agentID: "gone", stopsWork: false)),
            try call(RPCMethod.agentModels.name, AgentModelsParams(agent: .claude)),
            try call(RPCMethod.terminalList.name, Empty()),
            try call(
                RPCMethod.terminalAttach.name,
                TerminalAttachParams(
                    sessionId: session,
                    resume: TerminalPosition(epoch: 1, offset: 1),
                    size: size,
                    inputStream: 1,
                    historyRows: 1
                )
            ),
            try call(RPCMethod.terminalDetach.name, TerminalDetachParams(sessionId: session, streamId: 1)),
            try call(RPCMethod.terminalControlTake.name, TerminalControlTakeParams(sessionId: session, size: size)),
            try call(RPCMethod.terminalResize.name, TerminalResizeParams(sessionId: session, size: size, control: 1)),
            try call(RPCMethod.terminalSnapshot.name, TerminalSnapshotParams(sessionId: session, streamId: 1)),
            try call(RPCMethod.terminalSignal.name, TerminalSignalParams(sessionId: session, signal: .interrupt)),
            try call(RPCMethod.terminalPasteUpload.name, TerminalPasteParams(sessionId: session, name: "a", upload: 1)),
        ]
        let auth = AgentSetupCall.authStatus
        calls.append(try call(auth.method, auth))
        let list = WorkspaceCall.list(project: URL(filePath: project, directoryHint: .isDirectory))
        calls.append(try call(list.method, list))
        calls.append(try call(PlaceCall.list.method, PlaceCall.list))
        calls.append(try call(PowerCall.status.method, PowerCall.status))
        for one in [
            BacklogCall.load(project: project), .change(project: project, changes: backlog),
        ] { calls.append(try call(one.method, one)) }
        for one in [
            ReviewNotesCall.load(project: project),
            .change(project: project, changes: ReviewNotesChanges(from: [:], to: [project: notes])),
        ] { calls.append(try call(one.method, one)) }
        for one in [
            ProjectsCall.list, .workspaces(project: ProjectID()), .agentWorktrees(under: here), .deleteFacts(here),
            .deleteWorkspace(here, agreed: WorkspaceDeleteAgreement(key: "")), .undoDelete(id: id),
            .renameWorkspace(here, name: "n"), .actOnSetup(here, .stop),
        ] { calls.append(try call(one.method, one)) }
        for one in [
            InboxCall.list, .get(id: id), .delete(id: id), .restore(id: id, trashed: ""),
            .archive(id: id, isArchived: true), .markSeen(id: id), .rows(list: .inbox, after: row),
            .takePoint(id: id, point: 0, by: .backlogTask(project: ProjectID(), number: 1)),
            .freePoint(id: id, point: 0, backlogTask: 1),
        ] { calls.append(try call(one.method, one)) }
        for one in [NoticesCall.list(after: NoticePosition(journal: id, seq: 1)), .dismiss(ids: [id])] {
            calls.append(try call(one.method, one))
        }
        for one in [
            ConversationsCall.list(.running), .follow(.agent("gone"), id: id), .earlier(id: id),
            .item(id: id, revision: 0, number: 0), .stop(id: id), .rename(.agent("gone"), title: "t"),
        ] { calls.append(try call(one.method, one)) }
        for one in [
            ChangesCall.summary(address: here), .list(address: here), .diff(address: here, path: "a"),
            .content(address: here, path: "a"),
        ] { calls.append(try call(one.method, one)) }
        for one in [
            AutomationCall.list, .read(slug: "s", path: Automation.promptFileName), .runs(id: id), .running,
            .find(run: id), .output(run: run), .result(run: run), .follow(run: run, id: id), .stopFollowing(id: id),
            .request(.stop(runID: id)),
        ] { calls.append(try call(one.method, one)) }
        let settings = PushSettings(needsMe: true, done: true, automation: true, onlyAway: true)
        calls.append(try call(RPCMethod.pushSettings.name, settings))
        return calls
    }

    @Test("None of them stops the host, whatever it is, nor what is kept of it later")
    func extremes() async throws {
        let host = InProcessHost(automations: .idle())
        let project = "/nowhere/\(UUID().uuidString)"
        await host.engine.lists.laidOut(
            URL(filePath: project, directoryHint: .isDirectory),
            as: WorktreeLayout(root: URL(filePath: "/nowhere"), repoKey: "workspaces")
        )
        let calls = try Self.calls(project: project)
        #expect(Set(calls.map(\.method)) == DeviceRights.calls)
        let window = try await host.client(as: .window)
        var sent = 0
        for (method, params) in calls {
            let changed = Self.extremes.flatMap(params.each)
            guard !changed.isEmpty else { continue }
            let device = try await host.client(as: .device(HostEngine.DeviceID(rawValue: method)))
            for params in changed {
                _ = try? await device.call(RPCMethod<Params, JSONValue>(method, changesState: false), params)
                sent += 1
            }
            _ = try await HostPower(client: window).status()
            let backlog = await HostBacklogStorage(client: window).load(project: project)
            #expect(backlog != nil, "\(method)")
            #expect(await HostReviewNotesStore(client: window).load(project: project) != nil, "\(method)")
        }
        #expect(sent > 100)
    }
}
