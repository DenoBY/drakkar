import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The panes on a server that belong to no place, the Scratch agent's and the Inbox's, once the server was removed
/// and added again: they go on through the client of its new link, their surfaces kept.
@MainActor
@Suite(.hangGuard)
struct ServerReaddedPanesTests {
    private struct Fixture {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let result: InitializeResult
        var host: HostID { result.hostId }
    }

    private func fixture() async throws -> Fixture {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(
            writeHookSettings: { _ in
                ClaudeLaunchFiles(
                    settings: URL(filePath: "/hooks.json"),
                    cleanSettings: URL(filePath: "/hooks-clean.json")
                )
            },
            supportFolder: URL(filePath: "/support/", directoryHint: .isDirectory),
            servers: server.parts
        )
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        return Fixture(harness: harness, server: server, result: result)
    }

    /// Removes the server, stops its old client for good and adds it again with a link of its own that answers.
    ///
    /// - Returns: The client of the new link.
    private func readd(_ fixture: Fixture) async throws -> HostClient {
        let (harness, server) = (fixture.harness, fixture.server)
        await harness.store.machines.remove(server.name)
        await server.client.disconnect()
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await server.host.connect())
        var saved = SavedServer(name: server.name, address: "dev@dev-1")
        saved.hostId = fixture.host.rawValue
        harness.store.machines.add(saved, link: PlaceStoresTests.Link(client: client))
        server.answers(harness, fixture.result)
        return client
    }

    @Test func theScratchAgentOfAServerRemovedAndAddedAgainGoesOnThroughItsNewClient() async throws {
        let fixture = try await fixture()
        let scratch = fixture.harness.store.scratch
        let tab = scratch.newTab(.agent, on: fixture.host)
        let here = scratch.newTab(.shell, on: nil)
        #expect(await eventually { here.pane?.command != nil })
        // The in-process host launches no agent: once it refused, the pane shows a session there, as a start leaves it.
        #expect(await eventually { if case .didNotStart(.refused) = tab.screen { true } else { false } })
        let pane = try #require(tab.pane)
        pane.serverSession = ServerSession(id: TerminalSessionID(rawValue: "s-9"), client: fixture.server.client)

        let client = try await readd(fixture)

        #expect(tab.pane === pane)
        #expect(tab.server?.client === client)
        #expect(pane.serverSession?.client === client)
        #expect(
            await eventually {
                await fixture.server.attached.moved.contains { $0.pane == pane.id && $0.client === client }
            }
        )
        await client.disconnect()
    }

    @Test func anInboxSessionOfAServerRemovedAndAddedAgainGoesOnThroughItsNewClient() async throws {
        let fixture = try await fixture()
        let panes = fixture.harness.store.inboxPanes
        let item = UUID()
        let session = InboxContinuation(
            itemID: item,
            sessionID: UUID().uuidString.lowercased(),
            automation: Automation(id: UUID(), name: "Night logs"),
            folder: URL(filePath: "/home/dev/.drakkar-host/automations/night-logs/", directoryHint: .isDirectory),
            server: fixture.host
        )
        panes.startOnServer(session, fixture.host, through: fixture.server.client)
        let pane = try #require(panes.pane(ofItem: item))
        // The in-process host launches no agent: once it refused, the pane shows a session there, as a start leaves it.
        #expect(await eventually { pane.status == .error })
        pane.serverSession = ServerSession(id: TerminalSessionID(rawValue: "s-9"), client: fixture.server.client)

        let client = try await readd(fixture)

        #expect(panes.pane(ofItem: item) === pane)
        #expect(panes.serverPanes.map(\.pane.id) == [pane.id])
        #expect(panes.serverPanes.first?.client === client)
        #expect(pane.serverSession?.client === client)
        #expect(
            await eventually {
                await fixture.server.attached.moved.contains { $0.pane == pane.id && $0.client === client }
            }
        )
        await client.disconnect()
    }
}
