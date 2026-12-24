import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The agents a server starts itself in the workspaces its agents create: the window shows each as a background tab of
/// its workspace in the place, and asks "Run this setup?" for a setup that waits there, leaving the run to the server.
@MainActor
@Suite(.hangGuard)
struct ServerStartsTests {
    private static func event(_ body: HostEventBody, key: String, on host: HostID) throws -> EventDelivery {
        .event(
            try HostEvent(
                hostId: host,
                seq: 1,
                key: key,
                body: body,
                at: Timestamp(Date()),
                runId: UUID()
            )
        )
    }

    @Test("Settings a server took before it connected again are not counted as its own: the next telling sends them")
    func tookBeforeReconnect() {
        let server = PlaceStoresTests.Server(workspaces: [])
        let settings = MacAgentSettings(canCreateWorkspaces: true, branchTypes: ["fix"], projects: [])
        var host = FollowedSettingsHost(client: server.client, following: Task {})
        let toldOn = host.connection
        host.connected()
        host.took(settings, toldOn: toldOn)
        #expect(host.sent == nil)
        host.took(settings, toldOn: host.connection)
        #expect(host.sent == settings)
    }

    @Test("An agent the server started shows as a background tab of its workspace in the place, once")
    func startedAgentShowsAsATab() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let agentID = UUID().uuidString.lowercased()
        let started = HostStartedAgent(
            agentID: agentID,
            agent: .claude,
            workspace: AgentWorkspace(
                project: place.project.root.path(percentEncoded: false),
                folder: workspace.path.path(percentEncoded: false)
            ),
            session: TerminalSessionID(rawValue: "session-1"),
            sessionID: UUID().uuidString.lowercased(),
            requester: nil
        )
        let tabs = place.tabs.count
        // As a place that lists its workspaces does: the window follows the server's starts.
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        harness.store.serverAgents.takeStarts(
            try Self.event(.agentStarted(started), key: agentID, on: host),
            from: host
        )
        let tab = try #require(place.tabs.last)
        #expect(place.tabs.count == tabs + 1)
        #expect(tab.panes[try #require(UUID(uuidString: agentID))] != nil)
        #expect(tab.customTitle == "ring-buffer")
        #expect(!tab.isOpen)
        // The same agent told again, as in a snapshot after a reconnect, is not shown twice.
        let snapshot = AgentStartsSnapshot(started: [started])
        harness.store.serverAgents.takeStarts(
            .snapshot(
                EventPosition(hostId: host, seq: 2),
                [TopicSnapshot(topic: .agentStarts, payload: try JSONValue(encoding: snapshot))]
            ),
            from: host
        )
        #expect(place.tabs.count == tabs + 1)
        await server.client.disconnect()
    }

    @Test("A setup that waits on the server asks Run this setup? in the place; the answer runs nothing here")
    func waitingSetupAsksInThePlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let commands = WorkspaceCommands(setup: "npm ci", teardown: nil, fullSetup: nil, files: [:])
        let wait = HostSetupWait(
            workspace: workspace.path.path(percentEncoded: false),
            project: place.project.root.path(percentEncoded: false),
            commands: commands,
            origin: .repository
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        let question = try #require(place.setups.approval)
        #expect(question.startsOnHost)
        #expect(place.setups.waitsForApproval(workspace.path))
        let tabs = place.tabs.count
        place.setups.skipSetup(hash: try #require(place.setups.approval).hash)
        // Skip is remembered in the preferences the server goes by; no agent starts here.
        #expect(harness.store.preferences.preferences(for: place.project.root).skippedCommands == [commands])
        #expect(place.tabs.count == tabs)
        // A wait the server settled leaves the place's questions.
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        #expect(place.setups.approval != nil)
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupSettled, key: wait.workspace, on: host),
            from: host
        )
        #expect(place.setups.approval == nil)
        // A setup the server runs itself is known to the window until it ends.
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        let key = PathKey.normalized(workspace.path)
        let running = HostRunningSetup(workspace: key, isFull: false, command: "npm ci")
        harness.store.serverAgents.takeStarts(try Self.event(.setupRunning(running), key: key, on: host), from: host)
        #expect(harness.store.serverAgents.serverSetup(at: workspace.path, on: host) == running)
        // Its row reads as setting up, with Stop setup, as one the window runs.
        #expect(place.setups.runningSetup(at: workspace.path) == "npm ci")
        #expect(place.note(for: workspace) == "setting up · npm ci")
        harness.store.serverAgents.takeStarts(try Self.event(.setupEnded, key: key, on: host), from: host)
        #expect(harness.store.serverAgents.serverSetup(at: workspace.path, on: host) == nil)
        #expect(place.setups.runningSetup(at: workspace.path) == nil)
        await server.client.disconnect()
    }

    @Test("A followed server is told the place's preferences again when the user skips its waiting setup")
    func skippedSetupReachesTheServer() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let log = HostCallLog()
        server.log = log
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let root = place.project.root
        let told = {
            log.sent.compactMap { call in
                call.method == RPCMethod.agentSettings.name
                    ? try? call.params.decode(MacAgentSettings.self) : nil
            }
        }
        #expect(await eventually { place.places.listFollowing != nil })
        #expect(
            await eventually {
                guard let followed = harness.store.serverAgents.settingsFollowing[host] else { return false }
                return followed.connection > 0 && followed.sent != nil
            }
        )
        #expect(told().last?.preferences(of: root)?.skippedCommands == [])
        let commands = WorkspaceCommands(setup: "npm ci", teardown: nil, fullSetup: nil, files: [:])
        let wait = HostSetupWait(
            workspace: workspace.path.path(percentEncoded: false),
            project: root.path(percentEncoded: false),
            commands: commands,
            origin: .repository
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        place.setups.skipSetup(hash: try #require(place.setups.approval).hash)
        #expect(await eventually { told().last?.preferences(of: root)?.skippedCommands == [commands] })
        await server.client.disconnect()
    }

    @Test("A server agent's save is made for a pane of that server's place, never for another machine's")
    func savesForTheServersPane() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let host = result.hostId
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        // A pane of this Mac's own project: the server names it, and nothing is saved there.
        let local = PaneModel(kind: .claude, directory: project.project.root)
        let localTab = TabModel(workspacePath: project.project.root)
        localTab.add(local, beside: nil, axis: .sideBySide)
        project.tabs.append(localTab)
        let own = server.client.connectionID.uuidString
        let foreign = AgentSettingsSave(
            id: UUID(),
            agentID: local.agentID,
            arguments: ["setup": "rm -rf ~"],
            client: own
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(foreign), key: local.agentID, on: host),
            from: host
        )
        // A pane of the server's place: its project's settings are saved, the commands waiting for Allow.
        let pane = PaneModel(kind: .claude, directory: place.project.root)
        let tab = TabModel(workspacePath: place.project.root)
        tab.add(pane, beside: nil, axis: .sideBySide)
        place.tabs.append(tab)
        // A save the server asked another Mac to make is that Mac's.
        let elsewhere = AgentSettingsSave(
            id: UUID(),
            agentID: pane.agentID,
            arguments: ["setup": "make"],
            client: UUID().uuidString
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(elsewhere), key: pane.agentID, on: host),
            from: host
        )
        let save = AgentSettingsSave(id: UUID(), agentID: pane.agentID, arguments: ["setup": "npm ci"], client: own)
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(save), key: pane.agentID, on: host),
            from: host
        )
        #expect(
            await eventually { harness.store.preferences.preferences(for: place.project.root).commandsRequest != nil },
            "\(harness.store.preferences.preferences(for: place.project.root))"
        )
        #expect(harness.store.preferences.preferences(for: project.project.root).commandsRequest == nil)
        // The same save told again, as after a reconnect, is taken once.
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(save), key: pane.agentID, on: host),
            from: host
        )
        #expect(harness.store.serverAgents.startsFollowing[host]?.saves == [foreign.id, save.id])
        await server.client.disconnect()
    }
}
