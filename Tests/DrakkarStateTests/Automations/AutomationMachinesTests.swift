import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// The automations of every machine in one list, and the move of one between machines: a server's rows beside this
/// Mac's, each change and run on the row's machine, a server that does not answer shown as last read.
@Suite("The automations of every machine", .serialized)
@MainActor
struct AutomationMachinesTests {
    typealias Server = InboxMachinesTests.Server

    private func automation(_ name: String) -> Automation {
        Automation(id: UUID(), name: name)
    }

    @Test("A server's automations join this Mac's under keys of their own, and are kept for while it is away")
    func merged() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let own = try await fixture.create("Morning logs")
        let client = try await server.client()
        // The same folder's name on both machines stays two rows.
        let theirs = try await HostAutomations(client: client).create(automation("Morning logs"), prompt: "Read.")
        fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let key = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { fixture.automations.entries.map(\.slug) == [own.slug, key] })
        #expect(fixture.automations.machine(ofRow: key) == server.id)
        #expect(fixture.automations.machine(ofRow: own.slug) == nil)
        #expect(fixture.automations.folderName(ofRow: key) == theirs.slug)
        #expect(fixture.app.machines.caches[server.id]?.automations?.map(\.slug) == [theirs.slug])
        // Only this Mac's ticks need its background program.
        #expect(!fixture.automations.hasTicks)
        await client.disconnect()
    }

    @Test("A change and a run of a server's automation go to the server")
    func actionsOnTheMachine() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let theirs = try await HostAutomations(client: client).create(automation("Disk watch"), prompt: "Look.")
        let id = try #require(theirs.automation?.id)
        fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let key = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { fixture.automations.entry(slug: key) != nil })

        try await fixture.automations.setEnabled(true, slug: key)
        #expect(await HostAutomations(client: client).list().first?.isEnabled == true)
        #expect(fixture.automations.entry(slug: key)?.isEnabled == true)

        try await fixture.automations.runNow(id)
        #expect(server.requests.pending().contains { $0.action == .runNow(automationID: id) })
        #expect(fixture.requests.pending().isEmpty)

        let files = try await fixture.automations.files(of: key)
        #expect(files.contains { $0.path == "PROMPT.md" })

        try await fixture.automations.delete(key)
        #expect(await HostAutomations(client: client).list().isEmpty)
        #expect(fixture.automations.entry(slug: key) == nil)
        await client.disconnect()
    }

    @Test("+ Add on a server's row makes the automation there, its row under the server's key")
    func createOnTheMachine() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        #expect(await eventually { fixture.app.appNotices.hostNotices.serversReady })
        fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let made = try await fixture.automations.create(automation("Disk watch"), prompt: "Look.", on: server.id)
        let theirs = try #require(await HostAutomations(client: client).list().first)
        #expect(made.slug == AutomationsStore.rowKey(theirs.slug, on: server.id))
        #expect(fixture.automations.machine(ofRow: made.slug) == server.id)
        #expect(theirs.isRunnable)
        #expect(await fixture.automations.services?.store.list().isEmpty == true)
        // A server that does not answer takes nothing.
        fixture.automations.syncServers(reached: [:], known: [server.id: "dev-1"], cached: [:])
        await #expect(throws: AutomationsStore.offlineRefusal("dev-1")) {
            try await fixture.automations.create(automation("Night logs"), on: server.id)
        }
        await client.disconnect()
    }

    @Test("What a server's agent asks for names it and its server, and is told of once, the server keeping it")
    func serverChangesNameTheirAuthor() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let works = try await HostAutomations(client: client).create(automation("Disk watch"), prompt: "Look.")
        let id = try #require(works.automation?.id)
        let author = AgentChangeAuthor(agent: .claude, place: "sundial", savedAt: Date(timeIntervalSince1970: 1e9))
        let edit = AutomationEdit(files: [.write(path: "PROMPT.md", data: Data("Look twice.".utf8))])
        let request = AutomationChangeRequest(by: author, AutomationChange(automation: id, kind: .save(edit)))
        try server.places.changeRequests.write(AgentRequests([request]))
        // The app syncs the machines of its own once it read their caches: that comes first, else it forgets this one.
        #expect(await eventually { fixture.app.appNotices.hostNotices.serversReady })
        fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let key = AutomationsStore.rowKey(works.slug, on: server.id)
        #expect(await eventually { fixture.automations.entry(slug: key)?.asked?.author == author })
        #expect(fixture.automations.entry(slug: key)?.isRunnable == true)
        // Told once its server said the window had not told it yet.
        let told = await eventually {
            fixture.app.noticeCenter.firstNotice { content in
                guard case .agentRequest(let notice) = content else { return false }
                return notice.id == request.id && notice.machine == "dev-1"
                    && notice.title == "claude wants to change an automation · Disk watch"
            } != nil
        }
        #expect(told)
        // The server keeps that the window told it: a relaunch of the window does not tell it again.
        #expect(
            await eventually { AutomationChangeLog(folder: server.places.folder).toldByApp(request.id, hash: "asked") }
        )
        let toldThere = await HostAutomations(client: client).told([request.id: "asked"], includingScheduler: false)
        #expect(toldThere == [request.id])

        let row = try #require(fixture.automations.entry(slug: key))
        try await fixture.automations.allow(try #require(row.asked), of: row)
        let prompt = server.places.automation(works.slug).appending(path: "PROMPT.md")
        #expect(try String(contentsOf: prompt, encoding: .utf8) == "Look twice.")
        #expect(fixture.automations.entry(slug: key)?.asked == nil)
        await client.disconnect()
    }

    @Test("A server that does not answer shows its automations as last kept, and takes no change")
    func offline() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let kept = AutomationEntry(
            slug: "disk-watch",
            folder: URL(filePath: "/home/dev/.drakkar-host/automations/disk-watch", directoryHint: .isDirectory),
            automation: automation("Disk watch"),
            status: .runnable,
            hash: nil,
            isEnabled: true,
            lastRun: nil
        )
        fixture.automations.syncServers(reached: [:], known: [server.id: "home-server"], cached: [server.id: [kept]])
        let key = AutomationsStore.rowKey("disk-watch", on: server.id)
        #expect(fixture.automations.entries.map(\.slug) == [key])
        #expect(fixture.automations.isOffline(key))
        await #expect(throws: AutomationsStore.offlineRefusal("home-server")) {
            try await fixture.automations.setEnabled(false, slug: key)
        }
        #expect(fixture.automations.entry(slug: key)?.isEnabled == true)

        // Forgotten with its machine.
        fixture.automations.syncServers(reached: [:], known: [:], cached: [:])
        #expect(fixture.automations.entries.isEmpty)
    }

    // MARK: - Moving

    @Test("A move takes an automation to the server with its runs and deletes it here; back it comes the same way")
    func move() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let mac = try #require(fixture.automations.services?.host)
        let own = try await fixture.create("Morning logs")
        let id = try #require(own.automation?.id)
        try fixture.runs.write(AutomationRun(id: UUID(), automationID: id, status: .done, startedAt: Date()))

        let steps = Steps()
        let there = try await AutomationMove(source: mac, target: HostAutomations(client: client))
            .run(AutomationMovePlan(slug: own.slug)) { steps.add($0) }
        #expect(there.allowed)
        #expect(steps.all.map(\.name) == ["sending", "importing", "deletingOnSource"])
        #expect(await HostAutomations(client: client).list().map(\.automation?.id) == [id])
        #expect(await HostAutomations(client: client).runs(of: id).count == 1)
        #expect(await mac.list().isEmpty)

        _ = try await AutomationMove(source: HostAutomations(client: client), target: mac)
            .run(AutomationMovePlan(slug: there.slug)) { _ in }
        #expect(await mac.list().map(\.automation?.id) == [id])
        #expect(await HostAutomations(client: client).list().isEmpty)
        await client.disconnect()
    }

    @Test("A move the target refuses changes nothing")
    func targetRefuses() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let mac = try #require(fixture.automations.services?.host)
        let own = try await fixture.create("Morning logs")
        let id = try #require(own.automation?.id)
        _ = try await HostAutomations(client: client).create(automation("Morning logs"), prompt: "Other.")

        await #expect(throws: AutomationMoveFailure.target(.automationMove(.exists(slug: own.slug)))) {
            try await AutomationMove(source: mac, target: HostAutomations(client: client))
                .run(AutomationMovePlan(slug: own.slug)) { _ in }
        }
        #expect(await mac.list().map(\.automation?.id) == [id])
        #expect(await HostAutomations(client: client).list().count == 1)
        await client.disconnect()
    }

    @Test("A change on the source during the move takes the target's copy back: it stays one, where it was")
    func changedOnTheWay() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let mac = try #require(fixture.automations.services?.host)
        let own = try await fixture.create("Morning logs")
        let id = try #require(own.automation?.id)
        let prompt = own.folder.appending(path: "PROMPT.md")

        await #expect(throws: AutomationMoveFailure.source(.automationMove(.changed))) {
            try await AutomationMove(source: mac, target: HostAutomations(client: client))
                .run(AutomationMovePlan(slug: own.slug)) { step in
                    if case .importing = step { try? Data("Delete the logs.".utf8).write(to: prompt) }
                }
        }
        #expect(await mac.list().map(\.automation?.id) == [id])
        #expect(await HostAutomations(client: client).list().isEmpty)
        await client.disconnect()
    }

    @Test("A clone that fails changes nothing; one that works gives the import the place's root")
    func clone() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let mac = try #require(fixture.automations.services?.host)
        let project = fixture.harness.root.path(percentEncoded: false)
        let own = try await fixture.create("Morning logs", projectPath: project)
        #expect(own.automation?.id != nil)
        let move = AutomationMove(source: mac, target: HostAutomations(client: client))

        await #expect(throws: AutomationMoveFailure.clone(.offline)) {
            try await move.run(
                AutomationMovePlan(slug: own.slug) { () async throws(HostError) -> String in
                    throw .offline
                }
            ) { _ in }
        }
        #expect(await mac.list().count == 1)

        let folder = fixture.base.appending(path: "sundial", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.path(percentEncoded: false)
        _ = try await move.run(
            AutomationMovePlan(slug: own.slug) { () async throws(HostError) -> String in place }
        ) { _ in }
        #expect(await HostAutomations(client: client).list().first?.automation?.projectPath == place)
        await client.disconnect()
    }

    @Test("A run under way refuses the move: nothing changes")
    func runningRefuses() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let client = try await server.client()
        let mac = try #require(fixture.automations.services?.host)
        let own = try await fixture.create("Morning logs")
        let id = try #require(own.automation?.id)
        try fixture.runs.write(AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date()))
        guard await mac.running()?.contains(where: { $0.automationID == id }) == true else {
            // A Mac without its scheduler counts no run as under way: the export does not refuse.
            await client.disconnect()
            return
        }
        await #expect(throws: AutomationMoveFailure.source(.automationMove(.running))) {
            try await AutomationMove(source: mac, target: HostAutomations(client: client))
                .run(AutomationMovePlan(slug: own.slug)) { _ in }
        }
        #expect(await HostAutomations(client: client).list().isEmpty)
        await client.disconnect()
    }

    @Test("A server's read that started before a newer one ended does not put back what that one read")
    func olderReadGivesWay() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let hold = HeldReply()
        let client = try await server.client(through: hold)
        let first = try await HostAutomations(client: client).create(automation("Disk watch"), prompt: "Look.")
        // Without the following of its changes: only the test's reads go there.
        fixture.automations.serverAutomations[server.id] = ServerAutomations(name: "dev-1", client: client)
        await fixture.automations.reloadServer(server.id)
        #expect(fixture.automations.entry(slug: AutomationsStore.rowKey(first.slug, on: server.id)) != nil)

        hold.arm("automation.list")
        let older = Task { await fixture.automations.reloadServer(server.id) }
        await hold.arrived.wait()
        let second = try await HostAutomations(client: client).create(automation("Night logs"), prompt: "Read.")
        let secondKey = AutomationsStore.rowKey(second.slug, on: server.id)
        await fixture.automations.reloadServer(server.id)
        #expect(fixture.automations.entry(slug: secondKey) != nil)
        hold.release()
        await older.value

        #expect(fixture.automations.entry(slug: secondKey) != nil)
        #expect(fixture.app.machines.caches[server.id]?.automations?.count == 2)
        await client.disconnect()
    }

    @Test("A server's read that fails leaves its automations as last read")
    func failedReadKeepsTheRows() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let server = try Server(base: fixture.base)
        let log = HostCallLog()
        let client = try await server.client(log: log)
        let theirs = try await HostAutomations(client: client).create(automation("Disk watch"), prompt: "Look.")
        fixture.automations.serverAutomations[server.id] = ServerAutomations(name: "dev-1", client: client)
        await fixture.automations.reloadServer(server.id)
        let key = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(fixture.automations.entry(slug: key) != nil)

        log.refuseNext(RPCMethod<AutomationCall, StreamedAnswer>("automation.list", changesState: false))
        await fixture.automations.reloadServer(server.id)

        #expect(fixture.automations.entry(slug: key) != nil)
        #expect(fixture.app.machines.caches[server.id]?.automations?.map(\.slug) == [theirs.slug])
        await client.disconnect()
    }
}

/// The steps a move told, in order.
private nonisolated final class Steps: Sendable {
    private let told = Mutex<[AutomationMoveProgress]>([])

    func add(_ step: AutomationMoveProgress) {
        told.withLock { $0.append(step) }
    }

    var all: [AutomationMoveProgress] { told.withLock { $0 } }
}

extension AutomationMoveProgress {
    /// The step's name, without what it carries.
    fileprivate var name: String {
        switch self {
        case .cloning: "cloning"
        case .sending: "sending"
        case .importing: "importing"
        case .deletingOnSource: "deletingOnSource"
        }
    }
}
