import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceInboxTests {
    private static let agent = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

    private final class Stand: @unchecked Sendable {
        let repository: TempRepository
        let host: InProcessHost
        let inbox: InboxFolder
        let window: HostClient
        let phone: HostClient
        let shop: ProjectID

        init() async throws {
            repository = try await TempRepository()
            var automations = AutomationRunnerParts.idle()
            let trash = EngineFolders.fresh()
            automations.trash = { file in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                let place = trash.appending(path: file.lastPathComponent)
                try FileManager.default.moveItem(at: file, to: place)
                return place
            }
            inbox = InboxFolder(places: automations.places)
            host = InProcessHost(agent: .fake, automations: automations, liveSessions: { AsyncStream { _ in } })
            window = try await host.client(as: .window)
            phone = try await host.client(as: .device(HostEngine.DeviceID(rawValue: "one")))
            let entry = WindowProjects.Entry(
                id: ProjectID(),
                name: "Shop",
                path: repository.url,
                lastOpened: nil,
                isOpen: true
            )
            shop = entry.id
            try await HostProjects(client: window).tell(WindowProjects(projects: [entry], agents: [.fake]))
        }

        func send(_ call: InboxCall, key: UUID = UUID()) async throws(HostError) {
            let method = RPCMethod<InboxCall, JSONValue>(call.method, changesState: call.changesState)
            _ = try await phone.call(method, call, requestKey: key)
        }

        func rows(_ list: InboxList, after place: InboxPlace? = nil) async throws -> InboxPage {
            let call = InboxCall.rows(list: list, after: place)
            let opened = try await phone.open(
                RPCMethod<InboxCall, StreamedAnswer>(call.method, changesState: false),
                call
            )
            return try await StreamedAnswer.read(InboxPage.self, from: opened.stream)
        }

        func item(_ kind: InboxItem.Kind, at seconds: Int = 0, archived: Bool = false) throws -> UUID {
            let item = InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Night logs",
                createdAt: Date(timeIntervalSince1970: Double(seconds)),
                title: "\(seconds)",
                body: "long text",
                kind: kind,
                archivedAt: archived ? Date(timeIntervalSince1970: 0) : nil
            )
            try inbox.write(item)
            return item.id
        }

        func report() throws -> UUID {
            try item(.report(plan: [InboxPlanPoint(title: "a"), InboxPlanPoint(title: "b")], startedTasks: []))
        }

        func taken(of report: UUID, point: Int = 0) -> InboxPlanPoint.Taken? {
            inbox.item(report)?.planPoints[point].taken
        }

        func addTask(_ number: Int) async throws {
            let task = BacklogTask(number: number, title: "t", createdAt: Date(timeIntervalSince1970: 0))
            let call = BacklogCall.change(
                project: PathKey.normalized(repository.url),
                changes: BacklogChanges(tasks: [.added(task, after: nil)], nextNumber: number + 1)
            )
            let _: BacklogChangeAnswer = try await window.call(RPCMethod(call.method, changesState: true), call)
        }

        func startAgent(inboxItem: UUID? = nil) async throws {
            let workspace = AgentWorkspace(
                project: PathKey.plain(repository.url),
                folder: PathKey.plain(repository.url)
            )
            _ = try await window.call(
                .agentStart,
                AgentStartParams.fake(
                    AgentPlacement(agentID: DeviceInboxTests.agent, workspace: workspace, inboxItem: inboxItem)
                )
            )
            await tell(.sessionStarted)
        }

        func tell(_ moment: AgentUnderTest.Moment) async {
            _ = await host.engine.receiveHook(
                AgentUnderTest.fake.request(moment, session: "s1", pane: DeviceInboxTests.agent)
            )
        }
    }

    @Test func questionsComeFirstThenPagesOfTheNewestWithoutTexts() async throws {
        let stand = try await Stand()
        let question = try stand.item(.question(options: [], answer: nil), at: -1)
        let count = InboxPage.limit + 5
        for second in 0..<count { _ = try stand.item(.digest, at: second) }
        let failure = InboxItem.Kind.failure(reason: "r", lastOutput: "o", errorCode: "timeout")
        let archived = try stand.item(failure, archived: true)

        let first = try await stand.rows(.inbox)
        #expect(first.rows.count == InboxPage.limit && first.rows.first?.id == question)
        let place = try #require(first.next)
        try await stand.send(.archive(id: first.rows[InboxPage.limit - 1].id, isArchived: true))
        let last = try await stand.rows(.inbox, after: place)
        #expect(last.next == nil)
        let titles = (first.rows + last.rows).dropFirst().map(\.title)
        #expect(titles == (0..<count).reversed().map { "\($0)" })
        let archive = try await stand.rows(.archive).rows
        #expect(archive.map(\.kind).contains(.failure(errorCode: "timeout")) && archive.map(\.id).contains(archived))
        #expect(try RPCCoding.encoder.encode(first).firstRange(of: Data("long text".utf8)) == nil)
    }

    @Test func pointAddedToTheBacklogIsTakenOnceAndFreedByItsNumber() async throws {
        let stand = try await Stand()
        let report = try stand.report()
        try await stand.addTask(7)
        let taker = InboxTaker.backlogTask(project: stand.shop, number: 7)
        let key = UUID()
        for _ in 0..<2 { try await stand.send(.takePoint(id: report, point: 0, by: taker), key: key) }
        let taken = try #require(stand.taken(of: report))
        #expect(taken.place == .backlog && taken.backlogTask == 7 && taken.project == "Shop")
        #expect(taken.projectPath.map(PathKey.normalized) == PathKey.normalized(stand.repository.url))
        #expect(stand.taken(of: report, point: 1) == nil)
        await #expect(throws: HostError.conflict) {
            try await stand.send(.takePoint(id: report, point: 0, by: taker))
        }
        await #expect(throws: HostError.conflict) {
            try await stand.send(.freePoint(id: report, point: 0, backlogTask: 8))
        }
        for _ in 0..<2 { try await stand.send(.freePoint(id: report, point: 0, backlogTask: 7)) }
        #expect(stand.taken(of: report) == nil)
    }

    @Test func pointOfAnAgentNamesWhereItWorks() async throws {
        let stand = try await Stand()
        let report = try stand.report()
        try await stand.startAgent()
        try await stand.send(.takePoint(id: report, point: 1, by: .agent(at: .agent(Self.agent))))
        let taken = try #require(stand.taken(of: report, point: 1))
        #expect(taken.mainCheckout != nil && taken.workspace == nil)
        #expect(taken.paneID == UUID(uuidString: Self.agent) && taken.sessionID == "s1")
        await #expect(throws: HostError.conflict) {
            try await stand.send(.freePoint(id: report, point: 1, backlogTask: 7))
        }
    }

    @Test func pointIsTakenOnlyByWhatTheMachineKnows() async throws {
        let stand = try await Stand()
        let report = try stand.report()
        try await stand.addTask(1)
        let known = InboxTaker.backlogTask(project: stand.shop, number: 1)
        let refused: [InboxCall] = [
            .takePoint(id: report, point: 0, by: .backlogTask(project: stand.shop, number: 9)),
            .takePoint(id: report, point: 0, by: .backlogTask(project: ProjectID(), number: 1)),
            .takePoint(id: report, point: 0, by: .agent(at: .agent("nobody"))),
            .takePoint(id: report, point: 0, by: .agent(at: .main(project: stand.shop))),
            .takePoint(id: report, point: 0, by: .agent(at: .workspace(project: stand.shop, id: UUID()))),
            .takePoint(id: report, point: 2, by: known), .takePoint(id: report, point: -1, by: known),
            .takePoint(id: UUID(), point: 0, by: known), .freePoint(id: UUID(), point: 0, backlogTask: 1),
            .freePoint(id: report, point: 2, backlogTask: 1),
        ]
        for call in refused {
            await #expect(throws: HostError.notFound, "\(call)") { try await stand.send(call) }
        }
        #expect(stand.taken(of: report) == nil)
    }

    @Test func workingAgentKeepsItsItemFromADeviceThatDeletesIt() async throws {
        let stand = try await Stand()
        let report = try stand.report()
        try await stand.startAgent(inboxItem: report)
        await stand.tell(.prompt("go on"))
        await #expect(throws: HostError.busy(.agentRunning)) { try await stand.send(.delete(id: report)) }
        #expect(stand.inbox.item(report) != nil)
        await stand.tell(.turnEnded("done"))
        try await stand.send(.delete(id: report))
        #expect(stand.inbox.item(report) == nil)

        let task = try stand.item(.started(InboxStartedTask(title: "t", status: .working)))
        await #expect(throws: HostError.busy(.agentRunning)) { try await stand.send(.delete(id: task)) }
        let ended = InboxCall.delete(id: task)
        let method = RPCMethod<InboxCall, InboxTrashedItem>(ended.method, changesState: true)
        #expect(try await stand.window.call(method, ended).trashed != nil)
    }

    @Test func noticeOfAnItemGoesOnceItIsSeenArchivedOrDeleted() async throws {
        let stand = try await Stand()
        func subjects() async throws -> [String] {
            try await HostNotices(client: stand.phone).list(after: nil).notices.map(\.subject)
        }
        for change in [InboxCall.markSeen(id:), { .archive(id: $0, isArchived: true) }, InboxCall.delete(id:)] {
            let item = try stand.item(.digest)
            let subject = HostNotice.subject(ofInboxItem: item)
            await stand.host.engine.post(HostNotice(at: Timestamp(Date()), kind: .automation, subject: subject))
            #expect(try await subjects() == [subject])
            try await stand.send(change(item))
            #expect(try await subjects().isEmpty)
        }
    }

    @Test func noticeOfAnItemTheWindowShowedGoes() async throws {
        let stand = try await Stand()
        let notices = HostNotices(client: stand.phone)
        let inbox = HostInbox(client: stand.window)
        let item = try stand.item(.digest)
        let subject = HostNotice.subject(ofInboxItem: item)
        await stand.host.engine.post(HostNotice(at: Timestamp(Date()), kind: .automation, subject: subject))
        try await inbox.update(item) { $0.title = "Another" }
        #expect(try await notices.list(after: nil).notices.map(\.subject) == [subject])
        try await inbox.update(item) { $0.isSeen = true }
        #expect(try await notices.list(after: nil).notices.isEmpty)
        #expect(stand.inbox.item(item)?.isSeen == true)
    }
}
