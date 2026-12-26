import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// The Inbox of every machine in one list: a server's items beside this Mac's, Answer, Archive and Delete on the
/// item's machine, a server that does not answer shown as last read.
@Suite("The Inbox of every machine", .serialized)
@MainActor
struct InboxMachinesTests {
    /// A server's host in memory, serving its own data folder.
    struct Server {
        let id = HostID(rawValue: "server-1")
        let support: AppSupportFolder
        let host: LocalHost

        init(base: URL, agent: AgentUnderTest = .claude) throws {
            support = AppSupportFolder(url: base.appending(path: "server", directoryHint: .isDirectory))
            let trash = base.appending(path: "ServerTrash", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            host = LocalHost.inProcess(
                agent: agent,
                watchesFolders: false,
                automations: .serving(support) { url in
                    let target = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
                    try FileManager.default.moveItem(at: url, to: target)
                    return target
                }
            )
            KeptHosts.keep(host)
        }

        var places: DrakkarHost.AutomationPlaces { DrakkarHost.AutomationPlaces(folder: support.url) }
        var folder: DrakkarHost.InboxFolder { DrakkarHost.InboxFolder(places: places) }
        var requests: DrakkarHost.AutomationRequestFolder {
            DrakkarHost.AutomationRequestFolder(places: places, log: DrakkarLog.silent)
        }

        /// A client of its host; with `hold`, the answers it gets come through it, with `log`, the calls it sends.
        func client(through hold: HeldReply? = nil, log: HostCallLog? = nil) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.build,
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            let connection = await host.connect()
            let logged = log?.wrap(connection) ?? connection
            _ = try await client.connect(over: hold?.wrap(logged) ?? logged)
            return client
        }

        func item(_ title: String, at date: Date, kind: InboxItem.Kind = .digest) throws -> InboxItem {
            let item = InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Night logs",
                createdAt: date,
                title: title,
                kind: kind
            )
            try folder.write(item)
            return item
        }
    }

    @Test("A server's items join this Mac's by time, each marked with its machine; a new one is told")
    func merged() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let now = Date()
        let own = try fixture.item(.digest, title: "Mac's", createdAt: now.addingTimeInterval(-60))
        let older = try server.item("Server's older", at: now.addingTimeInterval(-120))
        await fixture.inbox.reload()
        let client = try await server.client()
        fixture.inbox.syncServers(reached: [server.id: client], cached: [:])
        // Until its Inbox is read, the list says its items load.
        #expect(fixture.inbox.loadingServers == [server.id])
        #expect(await eventually { fixture.inbox.items.map(\.id) == [own.id, older.id] })
        #expect(fixture.inbox.loadingServers.isEmpty)
        #expect(fixture.inbox.machine(of: older.id) == server.id)
        #expect(fixture.inbox.machine(of: own.id) == nil)
        #expect(fixture.app.machines.caches[server.id]?.inbox?.map(\.id) == [older.id])

        let newer = try server.item("Server's newer", at: now)
        await fixture.inbox.reloadServer(server.id)
        #expect(fixture.inbox.items.map(\.id) == [newer.id, own.id, older.id])
        let told = fixture.app.noticeCenter.firstNotice { content in
            if case .automation(.inboxItem(let item, _, _, _)) = content { return item == newer.id }
            return false
        }
        #expect(told != nil)
        await client.disconnect()
    }

    @Test("A server's run asks for a task: the window takes the request there, and one it may not start fails there")
    func serverTaskRequest() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let automation = Automation(id: UUID(), name: "Night logs", tools: [AutomationInboxTools.startTaskName])
        _ = try await HostAutomations(client: client).create(automation, prompt: "Look.")
        let run = AutomationRun(id: UUID(), automationID: automation.id, status: .running, startedAt: Date())
        try DrakkarHost.AutomationRunStore(places: server.places, log: DrakkarLog.silent).write(run)
        let task = AutomationTaskRequest(runID: run.id, title: "Fix the logs", prompt: "Fix them.", project: "nowhere")
        _ = try server.requests.submit(.startTask(task), now: Date())
        // The app syncs the machines of its own once it read their caches: this Mac knows no server, so that comes
        // first, else it would forget this one.
        #expect(await eventually { fixture.app.appNotices.hostNotices.serversReady })
        fixture.inbox.syncServers(reached: [server.id: client], cached: [:])
        #expect(await eventually { fixture.inbox.items.contains { $0.title == "Can't start: Fix the logs" } })
        let item = try #require(fixture.inbox.items.first { $0.title == "Can't start: Fix the logs" })
        #expect(fixture.inbox.machine(of: item.id) == server.id)
        #expect(item.kind == .failure(reason: "Drakkar has no project named nowhere.", lastOutput: nil))
        #expect(await eventually { server.folder.item(item.id) != nil })
        #expect(server.requests.pending().isEmpty)
        #expect(fixture.requests.pending().isEmpty)
        await client.disconnect()
    }

    @Test("Archive, Delete and an answer go to the item's machine")
    func actionsOnTheMachine() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let report = try server.item("Report", at: Date())
        let doomed = try server.item("Doomed", at: Date().addingTimeInterval(-1))
        let question = try server.item(
            "Which project?",
            at: Date().addingTimeInterval(-2),
            kind: .question(options: [InboxOption(label: "billing", outcome: "Billing")], answer: nil)
        )
        let client = try await server.client()
        fixture.inbox.syncServers(reached: [server.id: client], cached: [:])
        #expect(await eventually { fixture.inbox.items.count == 3 })

        _ = fixture.inbox.archive(report.id)
        await fixture.inbox.writesEnded()
        #expect(server.folder.item(report.id)?.archivedAt != nil)

        _ = fixture.inbox.delete(doomed.id)
        await fixture.inbox.writesEnded()
        #expect(server.folder.item(doomed.id) == nil)

        #expect(await fixture.inbox.answer(question.id, label: "billing") == .sent)
        #expect(server.requests.pending().contains { $0.action == .answer(itemID: question.id, label: "billing") })
        #expect(fixture.requests.pending().isEmpty)

        guard case .blocked = await fixture.inbox.continueInTerminal(question.id) else {
            Issue.record("A server's item went on in a terminal here")
            return
        }
        await client.disconnect()
    }

    @Test("A server that does not answer shows its items as last kept, and takes no change")
    func offline() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let kept = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Disk watch",
            createdAt: Date(),
            title: "Disk almost full",
            kind: .digest
        )
        fixture.inbox.syncServers(reached: [:], cached: [server.id: [kept]])
        #expect(fixture.inbox.items.map(\.id) == [kept.id])
        // Nothing is on its way from a server that does not answer.
        #expect(fixture.inbox.loadingServers.isEmpty)
        #expect(fixture.inbox.machine(of: kept.id) == server.id)
        _ = fixture.inbox.archive(kept.id)
        _ = fixture.inbox.delete(kept.id)
        #expect(fixture.inbox.item(kept.id)?.archivedAt == nil)
        #expect(fixture.inbox.items.map(\.id) == [kept.id])

        // Forgotten with its machine.
        fixture.inbox.syncServers(reached: [:], cached: [:])
        #expect(fixture.inbox.items.isEmpty)
    }

    @Test("A change made here while a server's Inbox is read is not undone by that read")
    func changeDuringTheRead() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let report = try server.item("Report", at: Date())
        let hold = HeldReply()
        let client = try await server.client(through: hold)
        // Without the following of its changes: only the test's reads go there.
        fixture.inbox.serverInboxes[server.id] = ServerInbox(client: client)
        await fixture.inbox.reloadServer(server.id)
        #expect(fixture.inbox.item(report.id) != nil)

        hold.arm("inbox.list")
        let reading = Task { await fixture.inbox.reloadServer(server.id) }
        await hold.arrived.wait()
        fixture.inbox.markSeen(report.id)
        hold.release()
        await reading.value

        #expect(fixture.inbox.item(report.id)?.isSeen == true)
        await fixture.inbox.writesEnded()
        #expect(server.folder.item(report.id)?.isSeen == true)
        await client.disconnect()
    }
}
