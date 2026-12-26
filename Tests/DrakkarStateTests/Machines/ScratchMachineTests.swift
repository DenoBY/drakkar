import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tabs of the Scratch window on servers: an agent through its host with the clean profile in its Scratch folder, a
/// shell in a session there; the history of every machine; a server that does not answer.
@MainActor
@Suite(.hangGuard)
struct ScratchMachineTests {
    private static let support = URL(filePath: "/support/", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/notes/", directoryHint: .isDirectory)

    private struct Fixture {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let host: HostID
        var scratch: ScratchStore { harness.store.scratch }
    }

    private func fixture(log: HostCallLog? = nil) async throws -> Fixture {
        let server = PlaceStoresTests.Server(workspaces: [])
        server.log = log
        let harness = Harness(
            writeHookSettings: { _ in
                ClaudeLaunchFiles(
                    settings: URL(filePath: "/hooks.json"),
                    cleanSettings: URL(filePath: "/hooks-clean.json")
                )
            },
            supportFolder: Self.support,
            servers: server.parts
        )
        harness.files.add(Self.notes, .folder)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        return Fixture(harness: harness, server: server, host: result.hostId)
    }

    private func summary(_ id: String, title: String, in folder: URL, updated: TimeInterval) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: folder,
            title: title,
            titleSource: .generated,
            branch: nil,
            messageCount: 2,
            startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: updated),
            isHeadless: false,
            transcript: URL(filePath: "/t/\(id).jsonl")
        )
    }

    @Test(
        "A tab on a server starts a new session there: its host runs the clean agent in its Scratch folder, in no workspace"
    )
    func startsOnTheServerPicked() async throws {
        let log = HostCallLog()
        let fixture = try await fixture(log: log)
        let scratch = fixture.scratch

        let tab = scratch.newTab(.agent, on: fixture.host)

        #expect(await eventually { log.sent.contains { $0.method == RPCMethod.agentRun.name } })
        let call = try #require(log.sent.first { $0.method == RPCMethod.agentRun.name })
        let params = try call.params.decode(AgentRunParams.self)
        #expect(params.profile == .clean(permissionMode: .manual))
        #expect(params.placement.workspace == nil)
        let home = try #require(fixture.harness.store.machines.reached[fixture.server.name]?.home)
        #expect(params.cwd == home.appending(path: ".drakkar-host/scratch/").path(percentEncoded: false))
        let pane = try #require(tab.pane)
        #expect(params.placement.agentID == pane.agentID)
        #expect(tab.machine == fixture.host)
        #expect(tab.server?.host == fixture.host)
        // The in-process host launches no agents of its own: the window says why, in its words.
        #expect(await eventually { if case .didNotStart(.refused) = tab.screen { true } else { false } })
        let saved = try #require(scratch.saved)
        #expect(saved.lastMachine == fixture.host)
        #expect(saved.sessions.first?.machine == fixture.host)
        #expect(saved.sessions.first?.id == pane.sessionID)
        #expect(saved.tabs.map(\.machine) == [fixture.host])
    }

    @Test(
        "Use This Mac starts the tab's next session on this Mac in its own folder, where the next window's agent starts too"
    )
    func backToThisMac() async throws {
        let fixture = try await fixture()
        let tab = fixture.scratch.newTab(.agent, on: fixture.host)
        #expect(await eventually { tab.server != nil })

        tab.startOnThisMac()

        #expect(await eventually { tab.pane?.command != nil })
        #expect(tab.server == nil)
        #expect(tab.machine == nil)
        #expect(tab.pane?.directory == Self.support.appending(path: "scratch", directoryHint: .isDirectory))
        #expect(fixture.scratch.saved?.lastMachine == nil)
        #expect(fixture.scratch.tabs.count == 1)
    }

    @Test("A shell on a server runs in a session of its host in the Scratch folder there, and the quit ends it")
    func shellOnServer() async throws {
        let fixture = try await fixture()
        let terminals = fixture.server.terminals
        let tab = fixture.scratch.newTab(.shell, on: fixture.host)

        #expect(await eventually { tab.screen == .running })
        let home = try #require(fixture.harness.store.machines.reached[fixture.server.name]?.home)
        let folder = home.appending(path: ".drakkar-host/scratch/").path(percentEncoded: false)
        #expect(terminals.opened.withLock { $0 } == [folder])
        #expect(terminals.programs.withLock { $0 } == [nil])
        #expect(tab.pane?.serverSession?.id == TerminalSessionID(rawValue: "s-1"))
        #expect(fixture.scratch.lastMachine == nil)

        await fixture.harness.store.serverAgents.endServerShells()
        #expect(terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")])
    }

    @Test("A shell that ends on its server closes its tab; one that ended with the server stays with its last screen")
    func shellEnds() async throws {
        let fixture = try await fixture()
        let lost = fixture.scratch.newTab(.shell, on: fixture.host)
        let left = fixture.scratch.newTab(.shell, on: fixture.host)
        #expect(await eventually { lost.screen == .running && left.screen == .running })
        let lostPane = try #require(lost.pane)
        await fixture.server.attached.endWithMachine(lostPane.id, at: Date())
        fixture.scratch.paneExited(lostPane, code: 1)
        fixture.scratch.paneExited(try #require(left.pane), code: 1)
        #expect(await eventually { fixture.scratch.tabs.count == 1 })
        #expect(fixture.scratch.tabs.first === lost)
    }

    @Test("A shell its server refuses says why, and Try again opens it; closed while it opens, its session ends")
    func shellRefused() async throws {
        let fixture = try await fixture()
        let terminals = fixture.server.terminals
        terminals.refusal.withLock { $0 = .internal }
        let tab = fixture.scratch.newTab(.shell, on: fixture.host)
        #expect(await eventually { tab.screen == .didNotStart(.refused(ErrorText.of(HostError.internal))) })

        terminals.refusal.withLock { $0 = nil }
        tab.retry()
        #expect(await eventually { tab.screen == .running })
        fixture.scratch.close(tab)
        #expect(await eventually { terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
    }

    @Test(
        "An agent of a server whose sign-in expired starts once that is fine, however its tab opened; a shell at once"
    )
    func waitsForSignIn() async throws {
        let log = HostCallLog()
        let fixture = try await fixture(log: log)
        let signIns = PlayedSignIns()
        fixture.scratch.signIns = signIns
        let runs = { log.sent.count { $0.method == RPCMethod.agentRun.name } }
        fixture.scratch.agentTabOpened(on: fixture.host)
        fixture.scratch.show()
        let tab = try #require(fixture.scratch.activeTab)
        #expect(tab.waitsForSignIn)
        #expect(tab.status == .error)
        #expect(tab.pane == nil)
        let shell = fixture.scratch.newTab(.shell, on: fixture.host)
        #expect(await eventually { shell.screen == .running })
        #expect(runs() == 0)

        signIns.isExpired = false
        tab.retry()
        #expect(!tab.waitsForSignIn)
        #expect(await eventually { runs() == 1 })
    }

    @Test("A shell on a silent server says it is not connected; Try again waits for the server once more")
    func shellOnSilentServer() async throws {
        let fixture = try await fixture()
        fixture.harness.store.machines.noteUnreached(fixture.server.name)
        fixture.scratch.servers.wait = .milliseconds(50)
        let tab = fixture.scratch.newTab(.shell, on: fixture.host)
        #expect(await eventually { tab.screen == .didNotStart(.shellNotConnected) })
        #expect(tab.pane == nil)
        tab.retry()
        #expect(tab.screen == .starting)
        #expect(await eventually { tab.screen == .didNotStart(.shellNotConnected) })
    }

    @Test("What is told of a tab's agent goes to the host of its own machine")
    func factsGoToItsMachine() async throws {
        let log = HostCallLog()
        let fixture = try await fixture(log: log)
        let tab = fixture.scratch.newTab(.agent, on: fixture.host)
        #expect(await eventually { if case .didNotStart(.refused) = tab.screen { true } else { false } })
        let pane = try #require(tab.pane)
        let agents = fixture.harness.store.serverAgents
        #expect(
            agents.placements(of: pane) === agents.serverPlacements(of: fixture.host, client: fixture.server.client)
        )
        let here = fixture.scratch.newTab(.agent, on: nil)
        #expect(await eventually { here.pane?.command != nil })
        #expect(agents.placements(of: try #require(here.pane)) === agents.agentPlacements)
    }

    @Test("The history lists every machine's sessions with their machine, a silent server's as it last told them")
    func historyOfEveryMachine() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let serverFolder = URL(filePath: "/home/dev/.drakkar-host/scratch/", directoryHint: .isDirectory)
        fixture.harness.sessions.summaries.withLock {
            $0 = [summary("s-mac", title: "Flush DNS cache on macOS", in: Self.notes, updated: 300)]
        }
        fixture.server.sessions.summaries.withLock {
            $0 = [summary("s-dev", title: "Why is apt locked", in: serverFolder, updated: 200)]
        }
        scratch.restore(
            ScratchState(
                sessions: [
                    ScratchSessionRecord(id: "s-mac", agent: .claude, folder: Self.notes),
                    ScratchSessionRecord(id: "s-dev", agent: .claude, folder: serverFolder, machine: fixture.host),
                    ScratchSessionRecord(id: "s-gone", agent: .claude, folder: serverFolder, machine: fixture.host),
                ]
            )
        )

        let rows = await scratch.history()
        #expect(rows.map(\.id) == ["s-mac", "s-dev"])
        #expect(rows.map(\.machine) == [nil, fixture.host])
        #expect(rows.map(\.title) == ["Flush DNS cache on macOS", "Why is apt locked"])

        // The server stops answering: its session shows as it last told it.
        fixture.harness.store.machines.noteUnreached(fixture.server.name)
        let offline = await scratch.history()
        #expect(offline.map(\.id) == ["s-mac", "s-dev"])
        #expect(offline.last?.title == "Why is apt locked")
        #expect(offline.last?.date == Date(timeIntervalSince1970: 200))
        #expect(scratch.saved?.sessions.first { $0.id == "s-dev" }?.known?.title == "Why is apt locked")

        // A resume there waits for it a while, then says it is not connected.
        scratch.servers.wait = .milliseconds(50)
        scratch.open(session: "s-dev")
        let tab = try #require(scratch.activeTab)
        #expect(await eventually { tab.screen == .didNotStart(.notConnected) })
        #expect(tab.pane == nil)
        #expect(scratch.title(of: tab) == "Why is apt locked")
        #expect(scratch.lastMachine == fixture.host)
    }

    @Test("A saved machine gone from the list starts the window on this Mac")
    func goneMachineStartsOnThisMac() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        scratch.restore(ScratchState(lastMachine: HostID(rawValue: "removed-server")))

        scratch.show()

        #expect(await eventually { scratch.activeTab?.pane?.command != nil })
        #expect(scratch.activeTab?.server == nil)
        #expect(
            scratch.activeTab?.pane?.directory == Self.support.appending(path: "scratch", directoryHint: .isDirectory)
        )
    }

    @Test func scratchOpensTabsOnTheMachinePickedAndNamesTheServersOfItsHistory() {
        let thisMac = MachineSummary(name: "This Mac", address: "MacBook", kind: .thisMac)
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let requests = ScratchRequests()
        let model = ScratchMachineModel(machines: MachinesModel(thisMac: thisMac, servers: [dev1]))
        model.delegate = requests
        model.openTab(running: .shell, on: "dev-1")
        model.openTab(running: .codex, on: "This Mac")
        #expect(requests.asked == [.newTab(.shell, on: "dev-1"), .newTab(.codex, on: "This Mac")])

        let host = HostID(rawValue: "host-1")
        model.names = [host: "dev-1"]
        func row(on machine: HostID?) -> ScratchHistoryRow {
            ScratchHistoryRow(id: "s-1", title: "Cron syntax", date: .distantPast, machine: machine)
        }
        #expect(model.server(of: row(on: host)) == dev1)
        #expect(model.server(of: row(on: nil)) == nil)
        #expect(model.server(of: row(on: HostID(rawValue: "gone"))) == nil)
        // A program there while the server reconnects, is offline or updates; none while it answers.
        #expect(ScratchMachineModel.link(whileRunningOn: .connecting) == .reconnecting)
        #expect(ScratchMachineModel.link(whileRunningOn: .offline(since: "14:02")) == .detached(since: "14:02"))
        #expect(ScratchMachineModel.link(whileRunningOn: .updating) == .updating)
        #expect(ScratchMachineModel.link(whileRunningOn: .online) == nil)
        #expect(ScratchMachineModel.link(whileRunningOn: .failed(.signInExpired([.claude]))) == nil)
    }
}

@MainActor
private final class ScratchRequests: ScratchMachineDelegate {
    var asked: [ScratchMachineRequest] = []

    func perform(_ request: ScratchMachineRequest) { asked.append(request) }
}

@MainActor
private final class PlayedSignIns: ScratchSignIns {
    var isExpired = true

    func isSignInExpired(of agent: AgentKind, on host: HostID) -> Bool { isExpired }
}
