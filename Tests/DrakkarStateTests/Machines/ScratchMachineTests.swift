import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The machine of the Scratch window: a new session on the server picked, through its host with the clean profile in
/// its Scratch folder; the history of every machine with each session's machine; a server that does not answer.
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
                HookFiles(settings: URL(filePath: "/hooks.json"), cleanSettings: URL(filePath: "/hooks-clean.json"))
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
        "A server picked starts a new session there: its host runs the clean agent in its Scratch folder, in no workspace"
    )
    func startsOnTheServerPicked() async throws {
        let log = HostCallLog()
        let fixture = try await fixture(log: log)
        let scratch = fixture.scratch

        scratch.start(on: fixture.host)

        #expect(await eventually { log.sent.contains { $0.method == RPCMethod.agentRun.name } })
        let call = try #require(log.sent.first { $0.method == RPCMethod.agentRun.name })
        let params = try call.params.decode(AgentRunParams.self)
        #expect(params.profile == .clean(permissionMode: ScratchSettings().permissionMode))
        #expect(params.placement.workspace == nil)
        let home = try #require(fixture.harness.store.machines.reached[fixture.server.name]?.home)
        #expect(params.cwd == home.appending(path: ".drakkar-host/scratch/").path(percentEncoded: false))
        let pane = try #require(scratch.pane)
        #expect(params.placement.agentID == pane.agentID)
        #expect(scratch.machine == fixture.host)
        #expect(scratch.server?.host == fixture.host)
        // The in-process host launches no agents of its own: the window says why, in its words.
        #expect(await eventually { if case .didNotStart(.refused) = scratch.screen { true } else { false } })
        let saved = try #require(scratch.saved)
        #expect(saved.lastMachine == fixture.host)
        #expect(saved.sessions.first?.machine == fixture.host)
        #expect(saved.sessions.first?.id == pane.sessionID)
        #expect(scratch.sessionMachines[try #require(pane.sessionID)] == fixture.host)
    }

    @Test("This Mac picked again starts the next session on this Mac in its own folder")
    func backToThisMac() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        scratch.start(on: fixture.host)
        #expect(await eventually { scratch.server != nil })

        scratch.start(on: nil)

        #expect(await eventually { scratch.pane?.command != nil })
        #expect(scratch.server == nil)
        #expect(scratch.machine == nil)
        #expect(scratch.pane?.directory == Self.support.appending(path: "scratch", directoryHint: .isDirectory))
        #expect(scratch.saved?.lastMachine == nil)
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
                currentSession: "s-mac",
                sessions: [
                    ScratchSessionRecord(id: "s-mac", folder: Self.notes),
                    ScratchSessionRecord(id: "s-dev", folder: serverFolder, machine: fixture.host),
                    ScratchSessionRecord(id: "s-gone", folder: serverFolder, machine: fixture.host),
                ]
            )
        )

        let rows = await scratch.history()
        #expect(rows.map(\.id) == ["s-mac", "s-dev"])
        #expect(rows.map(\.machine) == [nil, fixture.host])
        #expect(rows.map(\.title) == ["Flush DNS cache on macOS", "Why is apt locked"])
        #expect(scratch.sessionMachines == ["s-dev": fixture.host, "s-gone": fixture.host])

        // The server stops answering: its session shows as it last told it.
        fixture.harness.store.machines.noteUnreached(fixture.server.name)
        let offline = await scratch.history()
        #expect(offline.map(\.id) == ["s-mac", "s-dev"])
        #expect(offline.last?.title == "Why is apt locked")
        #expect(offline.last?.date == Date(timeIntervalSince1970: 200))
        #expect(scratch.saved?.sessions.first { $0.id == "s-dev" }?.known?.title == "Why is apt locked")

        // A resume there waits for it a while, then says it is not connected.
        scratch.serverWait = .milliseconds(50)
        scratch.resume("s-dev")
        #expect(await eventually { scratch.screen == .didNotStart(.notConnected) })
        #expect(scratch.pane == nil)
    }

    @Test("A saved machine gone from the list starts the window on this Mac")
    func goneMachineStartsOnThisMac() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        scratch.restore(ScratchState(lastMachine: HostID(rawValue: "removed-server")))

        scratch.show()

        #expect(await eventually { scratch.pane?.command != nil })
        #expect(scratch.server == nil)
        #expect(scratch.pane?.directory == Self.support.appending(path: "scratch", directoryHint: .isDirectory))
    }
}
